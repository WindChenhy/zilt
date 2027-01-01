# Spec A：原生 Zig 官方插件打样（`vault`）与官方工具链去 `.mjs` 硬编码

> 本 Spec 由当前对话与前序路线规划综合生成，**按用户要求仅保存在本地仓库，不发布到 Issue Tracker、不添加标签**。
> 本阶段交付后续 2 个 Spec 中的第 1 个（原生插件打样与工具链支持），第 2 个（按平台 targets 分发）见 `PLUGIN_TARGETED_DISTRIBUTION.md`。

## Problem Statement

前序阶段已经为插件补齐了 `platformSupport` 元数据、统一 `invoke` 路由和 JS 运行时解析解耦，但官方插件仍全部是 Node `.mjs` 脚本：

1. 索引生成器硬编码要求每个官方插件必须有 `bin/<name>.mjs` 和 `zilt-plugin.test.json`；测试脚本也只按 `.mjs` 遍历源码目录 `bin/*.mjs` 做源码守卫，并在测试时默认通过 Node 拉起脚本。非 Node 的原生 Zig 插件无法进入官方精选目录与 CI 测试流水线。
2. 官方没有一个“零外部运行时依赖、纯 Zig + `plugin-kit` 编写、同时与宿主反向代理（`zilt/fs`）协作”的正式业务插件样板，无法验证并示范前序路线中“纯 Zig 核心逻辑写成模块，桌面编译成沙箱子进程插件”的架构路线。
3. 核心缺乏一个跨平台、纯软件实现、对标 Tauri `stronghold` 的强加密数据保险库能力；现有内置加密 store 在部分平台（Linux）存在明文落盘的已知边界。
4. 构建安装树目前只是把 `plugins/official` 源码原样复制到 `zig-out/plugins/official/`；新增 Zig 编译的官方插件后，需要保证构建产物能自动落进 `zig-out/plugins/official/<name>/bin/` 供宿主直接挂载，同时 CI 与文档中“10 个官方插件”的描述需要同步为真实数量。

## Solution

1. 新增第 11 个官方插件 **`vault`**：一个用 Zig 编写、以 `packages/plugin-kit` 为 stdio 服务框架的官方口令加密 KV 保险库插件。其核心加密与快照编解码写成纯 Zig 模块（仅依赖 Zig `std`，不依赖桌面壳，未来可直接交叉编译为静态库供移动端原生插件调用）；桌面入口为独立的原生可执行文件，不依赖用户机器安装 Node。
2. 加密与存储契约：密钥派生采用 **Argon2id（OWASP 基线参数：`m = 19456` KiB / `t = 2` / `p = 1`）**，加密采用 **XChaCha20-Poly1305（24 字节随机 nonce + 16 字节认证 tag，带 AAD 绑定）**；保险库以加密封装 JSON 快照形式持久化在宿主代理文件系统中（经 `zilt/fs` 读写，`permissions.fs` 仅申请 `appData/**`）。密钥仅驻留于插件进程内存，绝不写盘、不进设置、不打日志，锁定时主动清零。
3. 工具链去 `.mjs` 硬编码：
   - 构建系统在 `zig build` 时自动编译 `vault` 二进制，并将其安装到 `zig-out/plugins/official/vault/bin/`（同时整树安装清单、README 等到 `zig-out/plugins/official/vault/`），形成宿主可直接加载的完整插件目录。
   - 官方索引生成器不再强制要求 `bin/<name>.mjs`，改为校验必需文件（`zilt-plugin.test.json`、`README.md`）与 manifest 合法性，并在索引/描述中体现插件入口形态；为 `vault` 的分类、命令说明与 `platformSupport` 提供准确信息（`vault` 是纯 Zig 二进制，无 Node 运行时依赖，桌面三端 `full`，移动端 `none`）。
   - 官方插件测试脚本改为按 manifest `entry` 解析测试入口：对 `.mjs` 继续用 Node 拉起；对原生二进制则在已构建产物目录（`zig-out/plugins/official/<name>/` 下的 entry，回退源码目录）存在时直接 spawn 该二进制做 mock-host 端到端测试（含 `zilt/fs` 内存文件系统模拟）。源码守卫仅对 `.mjs` 文件做文本扫描；对 Zig 源码文件检查不直连裸 socket/HTTP 客户端（仅使用 `plugin-kit` 与 `zilt/fs` 代理）。
4. 提供面向 `vault` 的 `zilt-plugin.test.json` 契约/负向用例，确保仓库现有 `zilt plugin test` 工具链可直接运行。
5. 同步 README 与文档中“10 个官方插件”的静态描述为“11 个”（或使用不受数量漂移影响的中性表述 + 当前数量 11），保持 `check-docs`、`check-governance`、`check-plugin-api` 与 `gen-official-index --check` 全部通过。

## User Stories

1. 作为 **Zilt 应用开发者**，我希望有一个官方提供的 `vault` 插件，能用口令派生密钥把我的敏感配置/凭据加密保存在磁盘上，而不是依赖 Linux 上会明文落盘的普通 store。
2. 作为 **Zilt 应用开发者**，我希望 `vault` 的核心加解密逻辑不依赖任何外部 npm 包或 Node 运行时，以便打包分发后不增加用户环境门槛。
3. 作为 **Zilt 应用开发者**，我希望使用 Argon2id（OWASP 推荐基线参数）做口令派生密钥，并使用 XChaCha20-Poly1305 做认证加密（防止密文被篡改），以便获得可审计的强加密安全性。
4. 作为 **Zilt 应用开发者**，我希望加密快照格式带显式版本号和 KDF 参数（含随机盐），以便将来可以升级参数而不错误解密旧库。
5. 作为 **Zilt 应用开发者**，我希望加密时把插件名与快照版本作为 AAD 绑定进 AEAD，以便别人不能把一个合法密文块换到另一个上下文直接解开。
6. 作为 **Zilt 应用开发者**，我希望通过 `vault.create` 在宿主 `appData` 下的 `vaults/` 目录创建一个新保险库文件并解锁会话，以便立刻开始写入秘密。
7. 作为 **Zilt 应用开发者**，我希望通过 `vault.open` 用口令打开已有保险库文件：口令正确返回成功，口令错误或密文被篡改时明确返回认证失败错误且不产生部分写入，以便安全可靠地读取数据。
8. 作为 **Zilt 应用开发者**，我希望通过 `vault.set` 写入字符串值（键名非空且长度受限、单值大小受限，如 ≤ 64 KiB），并自动把最新加密快照写回宿主文件系统，以便修改持久生效。
9. 作为 **Zilt 应用开发者**，我希望通过 `vault.get` 按键读取字符串值（不存在返回明确的未找到错误或 `{found:false}` 结构——本 Spec 定为成功返回 `{found: boolean, value: string|null}`，便于调用方判空），以便简洁处理可选键。
10. 作为 **Zilt 应用开发者**，我希望通过 `vault.delete` 删除指定键并立即加密落盘（幂等：删除不存在的键返回成功且 `deleted:false`），以便清理秘密。
11. 作为 **Zilt 应用开发者**，我希望通过 `vault.keys` 列出当前保险库中所有键名（排序输出，不含值），以便做密钥浏览而不暴露秘密值本身。
12. 作为 **Zilt 应用开发者**，我希望通过 `vault.lock`（关闭并锁定会话）清除内存中的明文缓存与对称密钥（使用安全清零函数），使后续 `get/set/keys` 在未重新 `open` 前拒绝执行（返回 `VaultLocked`），以便敏感数据不在内存中长期驻留。
13. 作为 **Zilt 应用开发者**，我希望通过 `vault.status` 查询保险库当前是否解锁、当前文件路径与键数量（绝不返回密钥或值），以便界面展示保险库状态。
14. 作为 **安全审计者**，我希望 `vault` 的所有文件读写 100% 通过宿主反向代理 `zilt/fs`（scope `appData`），插件进程本身不直接调用 OS 文件读写 API，以便宿主路径逃逸检查与 ACL 强制生效。
15. 作为 **安全审计者**，我希望 `vault` 的 `permissions.fs` 只声明 `appData/**`，且不声明任何 `http` 权限，以便符合最小权限原则。
16. 作为 **插件调用方**，我希望 `vault` 的文件参数（如 `name` 或 `path`）经过严格白名单校验（只允许字母数字、`-`、`_`、`/` 子路径，拒绝 `..`、绝对路径、反斜杠、盘符与控制字符），并固定落在 `vaults/` 目录下以 `.vault.json` 结尾，以便杜绝目录逃逸与任意文件覆盖。
17. 作为 **插件调用方**，我希望传入非法 JSON、缺口令、口令长度不足（如 < 8 字符）或空口令时得到明确的稳定错误名（如 `InvalidArgs` / `WeakPassword`），且不在错误消息或日志中回显口令内容，以便安全排障。
18. 作为 **插件调用方**，我希望每个保险库在同一进程内以单个活动会话（或按 vault 路径映射的多会话——本 Spec 定为**单活动会话模型**，`open`/`create` 切换保险库前自动锁定旧会话）运行，以免混淆多个库的解锁状态。
19. 作为 **插件调用方**，我希望设置合理的资源上限（保险库明文 JSON 总大小上限如 4 MiB、键数上限 10000、口令长度 8..1024 字节），防止异常输入耗尽内存。
20. 作为 **Zilt 框架作者**，我希望 `vault` 的核心密码学与快照逻辑位于独立的纯 Zig 模块（输入输出字节、不碰 stdio 与进程），以便核心算法能用 Zig 原生单测覆盖已知向量、往返、篡改拒绝与参数边界测试。
21. 作为 **Zilt 框架作者**，我希望在 `zig build` 后能在 `zig-out/plugins/official/vault/` 直接看到完整的 `zilt-plugin.json` 和对应平台的 `bin/` 可执行文件，以便把该目录写进 `Config.plugins` 即可加载。
22. 作为 **Zilt 框架作者**，我希望 `node scripts/gen-official-index.mjs` 不再因为没有 `bin/vault.mjs` 而报错，并能正确把 `vault` 分类为“安全与凭据”、在 `INDEX.json` 中包含其平台支持矩阵与入口形态信息。
23. 作为 **Zilt 框架作者**，我希望 `node scripts/test-official-plugins.mjs` 能对编译好的 `vault` 原生二进制运行 mock-host 测试（模拟 `zilt/fs` 读写内存文件表），端到端验证 create/set/get/delete/keys/lock/status/open 往返、错误口令拒绝、篡改密文拒绝与路径逃逸拒绝，以便 CI 对 Zig 官方插件也有真实协议级回归测试。
24. 作为 **Zilt 框架作者**，我希望测试脚本对原生二进制插件跳过 `.mjs` 文本源码守卫（避免扫二进制字节产生误报），但仍校验其 `zilt-plugin.test.json` 和 README 存在且 `provides.commands` 与握手 `tools/list` 完全一致。
25. 作为 **Zilt 框架作者**，我希望 `vault` 提供合法的 `zilt-plugin.test.json`，当入口二进制可用时 `zilt plugin test <安装目录>` 能跑通基本契约用例。
26. 作为 **Zilt 维护者**，我希望文档与指南中的官方插件数量从 10 更新为 11（或指向 `INDEX.json` 计数的稳定表述），并保持所有治理、文档与索引漂移门禁通过。

## Implementation Decisions

### A. 模块划分与边界

- **纯 Zig 核心模块（Vault Core）**：独立源码文件，仅 `@import("std")`，不导入 `zilt` 桌面壳模块。职责：
  - 常量契约：Argon2id 参数（`t = 2, m = 19456` KiB, `p = 1`）、salt 16 字节、XChaCha20 nonce 24 字节、tag 16 字节、AAD 固定字节前缀（如 `"zilt-vault-v1"`）。
  - 文件信封（Envelope）JSON 结构契约（snake_case 字段）：
    ```json
    {
      "format": "zilt-vault",
      "version": 1,
      "kdf": { "alg": "argon2id", "t": 2, "m": 19456, "p": 1, "salt_b64": "<base64>" },
      "cipher": { "alg": "xchacha20poly1305", "nonce_b64": "<base64>", "data_b64": "<base64 密文不含 tag>", "tag_b64": "<base64 16B tag>" }
    }
    ```
    （说明：XChaCha20Poly1305 的 `encrypt` 签名把 `c` 与 `tag` 分开输出、`decrypt` 分开接收，因此把 `data_b64` 与 `tag_b64` 分开存储在 envelope 里最贴合底层 API，无需手动拼接/切分 tag。）
  - 明文数据模型：扁平字符串键值映射（`key -> string`），序列化为规范 JSON 对象（按 key 字典序排序输出，保证相同数据产生确定明文；加密时因 nonce 随机，每次写盘密文不同）。
  - 核心 API（纯内存函数）：
    - `seal(alloc, io, password, plain_json) ![]u8`：生成随机 salt/nonce → Argon2id 派生 32B key → XChaCha20Poly1305 加密 → 返回 envelope JSON 字节。
    - `open(alloc, io, password, envelope_json) ![]u8`：严格校验 envelope 结构/版本/算法/长度上限 → Argon2id 派生 key → 解密并校验 tag（失败返回 `AuthenticationFailed`）→ 校验明文为合法 JSON 对象后返回明文字节。
    - 辅助键值操作与规范化 JSON 序列化辅助（或在会话层用 `std.json` / 自定义有序 map 管理键值，序列化后调用 `seal`）。核心模块自身暴露的公开类型含明确错误集（`InvalidEnvelope`、`UnsupportedFormat`、`WeakPassword`、`AuthenticationFailed`、`PayloadTooLarge`、`OutOfMemory` 等），不依赖任何文件 IO。
- **桌面插件入口（stdio MCP 服务）**：
  - 依赖 `plugin-kit` 的 `server` 模块，用 `serveStdio` 运行，声明 `ServerOptions{ .name = "vault", .version = "1.0.0", .tools = ... }`。
  - 会话状态：单活动会话结构体（当前保险库相对路径 `?[]const u8`、解锁后的派生 `key: [32]u8`、内存中的键值映射表 `StringHashMap`（值为 allocator 字符串）、是否解锁 `unlocked: bool`）。为避免保存密码，**每次写盘用会话内保存的派生 key 和新的随机 nonce 直接加密**（`sealWithKey` 内部接口，避免 `set` 每次做 Argon2）；仅在 `create`/`open` 时执行 Argon2 KDF（减少解锁后每次写盘的延迟并避免在内存保留明文口令）。
    - 核心模块相应提供 `deriveKey(io, password, salt) ![32]u8` 与 `encryptSnapshot(alloc, io, key, plain_json) !EnvelopeParts` / `sealWithDerivedKey(...)` / `decryptSnapshot(...)` 组合接口，`seal`/`open` 只是其上的便捷包装。
  - 文件读写全部通过 `host.fsRead("appData", full_rel_path)` 与 `host.fsWrite("appData", full_rel_path, envelope_bytes)`；`full_rel_path` 形如 `vaults/<name>.vault.json`。
  - 反向 RPC 回包解析：`Reply.ok` 的 JSON 字符串解析出 `data_b64`（base64 解码为文件字节）；`Reply.err` 的错误名字符串含 `NotFound` 时，`open` 返回 `VaultNotFound` 而 `create` 正常新建（若文件已存在，`create` 默认拒绝覆盖并报 `AlreadyExists`，除非显式传 `overwrite: true`——默认拒绝覆盖更安全！）。
  - 锁定时（`lock`、切换库前或进程退出）：密钥与明文缓冲区用 `std.crypto.utils.secureZero` 清零，键值 map 释放；`locked` 状态下除 `open`/`create`/`lock`/`status` 外的命令均报 `VaultLocked`（写入 `host.error_message` 后返回 error）。
  - 命令列表（manifest `provides.commands` 与 `tools/list` 必须完全一致）：`create`、`open`、`set`、`get`、`delete`、`keys`、`lock`、`status`（共 8 个命令，无自定义事件 `events: []`）。
  - 参数与输出契约：
    - `create`：入参 `{path: string, password: string, overwrite?: boolean}`；成功输出 `{ok: true, path: "<full_rel_path>", created: true}`。
    - `open`：入参 `{path: string, password: string}`；成功输出 `{ok: true, path: "...", keys: <number>}`。
    - `set`：入参 `{key: string, value: string}`；成功输出 `{ok: true, size: <value 字节数>}`。
    - `get`：入参 `{key: string}`；成功输出 `{found: bool, value: string|null}`。
    - `delete`：入参 `{key: string}`；成功输出 `{ok: true, deleted: bool}`。
    - `keys`：入参 `{}`；成功输出 `{keys: [string, ...]}`（字典序排序）。
    - `lock`：入参 `{}`；成功输出 `{ok: true, locked: true}`（幂等）。
    - `status`：入参 `{}`；成功输出 `{locked: bool, path: string|null, keyCount: number}`。
    - 入参路径参数名统一为 `path`（逻辑上相对于 `vaults/` 目录的名字，可带 `.vault.json` 后缀或不带后缀——统一规范化：去掉可选 `.vault.json` 后缀后追加 `.vault.json`；限制规范化后文件名主体不含 `..`、不以 `/` 开头/结尾、无反斜杠、无控制字符、仅含 `[A-Za-z0-9._/-]` 且每个路径段非空不为 `.` 或 `..`，最大长度 120）。参数校验失败设 `host.error_message` 为稳定错误名（`InvalidPath` / `InvalidArgs` / `WeakPassword` / `InvalidKey` / `TooLarge` 等）并返回 error。

### B. 构建与安装集成

- 构建脚本在官方插件区块中，为 `vault` 创建 Zig 模块（root 源码位于插件目录的 `src/main.zig`，通过主构建已有的 `plugin_kit` 模块依赖导入）并编译为可执行文件（名称 `vault`）。
- 通过 `addInstallArtifact` 安装到自定义目标目录 `plugins/official/vault/bin`（这样 `zig build` 默认 install 步骤后，产物落在 `zig-out/plugins/official/vault/bin/vault[.exe]`），与既有 `addInstallDirectory("plugins/official")` 复制过去的 manifest/README 合并成完整插件目录。
- 核心模块同步暴露进构建测试（把核心模块的 Zig 单测挂入项目测试套件/在核心模块文件内写 `test` 并确保 `build.zig` 的测试步骤包含该模块测试——例如把 `vault` 的测试 step 依赖加到 `zig build test` 或让主 `root.zig` 引用该核心模块使测试被 `zig build test` 覆盖，选择侵入最小且不污染运行时链接的方式：在 `build.zig` 中给测试步骤添加该核心文件的测试编译单元并挂到既有 `test` step 依赖上）。
- `vault` 源码目录结构：`zilt-plugin.json`、`src/main.zig`、`src/core.zig`（核心模块）、`zilt-plugin.test.json`、`bin/README.md`（说明本目录二进制由 `zig build` 生成到 `zig-out/plugins/official/vault/bin/`，保证源码目录 `bin` 存在且不含 `.mjs` 占位误导；源码 `zilt-plugin.json` 的 `entry` 按 manifest 规范写三端对应路径：`bin/vault.exe` / `bin/vault` / `bin/vault`）。
- 插件 manifest 权限：`permissions.fs = ["appData/**"]`，无 `http`；`sandbox: "optional"`；`platforms` 为三端，`platformSupport` 写 `windows/macos/linux` 为 `full`、`ios/android` 为 `none`（notes：`纯 Zig 原生插件；移动端需静态链接形态，本阶段提供桌面进程外插件`）。分类归入 `"安全与凭据"`。

### C. 官方索引与测试脚本去硬编码

- **索引生成器**：
  - 必需文件检查改为：`zilt-plugin.json`、`zilt-plugin.test.json`；**不再要求 `bin/<dir>.mjs` 存在**，改为校验 manifest `entry` 字段在声明的进程外 `platforms` 上齐全且为相对路径。
  - `CATEGORY` 增加 `vault: '安全与凭据'`，`CMD_DESC` 补齐 8 个命令的中文说明。
  - `INDEX.json` 各条目增加 `entry` 字段（从 manifest 原样提取的对象，便于外部知道启动方式）；权限、命令、`platformSupport` 逻辑保持不变。
  - 运行时前提说明文字改为更准确的中性描述（不再笼统写“全部官方插件都是 `.mjs`”），区分 Node 脚本入口（`.mjs`/`.js`）与原生二进制入口。
  - 各插件 README 权限段落中关于“经 `zilt/fs` / `zilt/http` 代理”的通用描述保持正确（`vault` 仅用 `zilt/fs`，描述中保留“按声明使用反向 RPC”的中性表述）。

- **官方插件测试脚本（mock-host）**：
  - `PluginClient` 扩展支持按插件入口启动：构造函数接收可执行命令与参数数组（对 `.mjs` 传 `[process.execPath, scriptPath]`；对原生二进制传 `[binaryPath]`）。
  - 为每个官方插件解析测试二进制/脚本路径：若入口为 `.mjs`/`.js` → 源码目录对应路径；否则依次查找 `<repo>/zig-out/plugins/official/<name>/<entry>`（若 `zig-out` 不存在该文件则回退 `<repo>/plugins/official/<name>/<entry>`）。若原生二进制尚未构建 → 报明确提示（引导先运行 `zig build`）并标记失败（CI 在跑该脚本前均先执行 `zig build`）。
  - 新增 `testVault()`：
    - 在 mock host 内存里维护一个 Map 模拟宿主 `appData` 文件系统（支持 `op: 'read'` 不存在时回 JSON-RPC error `message: 'NotFound'`、`op: 'write'` 写入 base64 数据并返回 `{written: n}`）。
    - 验证 `tools/list` 与 manifest `provides.commands` 完全一致（8 个命令）。
    - 覆盖端到端流程：`status`（locked=true）→ 未解锁调 `set` 报 `VaultLocked` → `create`（path `main`）→ `set`（key `api_key`，value 带 Unicode 的字符串）→ 检查模拟文件系统中已写入文件且**原始字节不含明文 `api_key` 值**（验证确实落盘的是密文！）→ `lock`（锁定后 `get` 报 `VaultLocked`）→ 用错误口令 `open` 报认证失败 → 用正确口令 `open` 后 `get` 取回原 Unicode 值 → `set` 第二个键、`keys` 排序返回 → `delete` 幂等验证 → 篡改 mock 文件中密文一个字节后 `lock`+`open` 必须报认证失败（防篡改验证！）→ 关闭重开新会话实例（跨进程持久化验证：关闭当前 `client`，新建一个 `PluginClient` 连接同一 mock fs，重新 `open` 能读出正确值！）→ 路径逃逸负向用例（`path: "../evil"`、`path: "/abs"`、含反斜杠路径均报 `InvalidPath`）。
    - 检查 `vault` 的 Zig 源码（`src/*.zig`）不含直接文件系统/网络裸调用标记（静态源码约束：`std.fs` / `std.net` / `std.http` 不出现在插件源码 `src/` 中——反向代理只通过 `plugin-kit` 发起，保证插件逻辑与代理边界清晰）。

### D. 文档与治理同步

- 搜索仓库内说明“10 个官方插件”的文档（`README.md`、`docs/ZILT.md`、`website/` 多语言文档中的英文源文件至少更新主语言中文页，其它机器翻译语言页若门禁不强制可同步最小替换为 11 或保持指向生成索引——实现时先 grep 确认 `check-docs`/`check-governance` 校验范围，确保门禁全绿且核心文档准确），更新为当前 **11 个官方插件**（并注明新增 `vault` 为 Zig 原生加密保险库插件）。
- `docs/ZILT.md` 官方插件表/描述补充 `vault` 及其加密参数与代理边界；`website/guide/plugins.md` 官方插件说明更新数量与 Zig 二进制插件示例。
- 治理测试与 `PLUGIN_API.md` 生成器会自动发现 `plugins/official/vault` 目录（通过 manifest 解析读取），重生成后自动包含 11 个插件索引与平台表——确认 `check-plugin-api` 同步通过。

## Testing Decisions

### 测试原则
- 核心加密纯函数用 Zig 单元测试直接测算法外部契约（往返、错误口令、密文篡改、AAD 篡改、非法 envelope、参数越界），覆盖已知性质而不测私有实现细节。
- 插件服务外部行为通过两个高层 seam 验证：① 官方 mock-host Node 测试直接 spawn 编译出的真实 `vault` 二进制走完整 stdio JSON-RPC 与模拟宿主反向 RPC；② `zilt plugin test` 契约夹具测试。
- 源码守卫不扫描二进制文件；`.mjs` 插件守卫保持原样不回归。

### Seams 与用例

1. **Seam 1：Vault 核心模块 Zig 单元测试（挂入 `zig build test`）**
   - 覆盖：正常 `create`/`seal`→`open` 往返（含中文/emoji 值与多键）；错误口令 `open` → `AuthenticationFailed`；密文改 1 字节 → `AuthenticationFailed`；tag 改 1 字节 → `AuthenticationFailed`；salt/nonce 字段非法 base64 或长度错误 → `InvalidEnvelope`；`format`/`version`/`alg` 不符 → `UnsupportedFormat`；弱口令（<8 字节）→ `WeakPassword`；超大明文超限 → `PayloadTooLarge`；同一口令两次 seal 产生不同 nonce/密文但解出相同明文。
   - Prior art：项目内纯函数 Zig 测试模式（如 `crypto` 相关纯逻辑单测、`plugin_manifest.zig` 测试）。

2. **Seam 2：官方插件 mock-host 测试（`test-official-plugins.mjs` 新增 `testVault`）**
   - 按 User Story 23 与 Implementation Decisions C 中列出的完整流程与负向用例执行；覆盖跨实例（进程重启后）用口令恢复加密文件、模拟宿主文件不落明文断言。
   - 同时验证全部原有 10 个 `.mjs` 官方插件测试与源码守卫零回归。

3. **Seam 3：构建产物布局与 CLI 契约测试 + 治理门禁**
   - 构建后断言 `zig-out/plugins/official/vault/` 下同时存在 `zilt-plugin.json` 与平台对应的 `bin/vault[.exe]`。
   - 在 `zig-out/plugins/official/vault` 上运行 `zilt plugin check` 与 `zilt plugin test`（若 `zilt-plugin.test.json` 的用例包含依赖宿主 `zilt/fs` 回调的写盘操作，则 `zilt-plugin.test.json` 仅放**无需宿主 fs 代理的命令调用**如 `status`、`lock`、参数负向校验等——先核实 `plugin_dev.runTest` 遇到插件发反向 RPC 时是否能模拟宿主 fs：若它只发 `tools/call` 而不处理反向 `zilt/fs`，则 `zilt-plugin.test.json` 只包含纯内存/参数校验命令用例如 `status`（返回 `locked:true`）和 `lock`（`ok:true`）以及 `get`（报 `VaultLocked` 期望错误文本）——实现时读 `runTest` 的 `expect` 匹配规则来精确编写 fixture）。
   - 运行 `zig build check-plugin-api`、`zig build check-governance`、`zig build check-docs`、`node scripts/gen-official-index.mjs --check`、`zig build test`（除已确认的本机预存 AppContainer 环境失败外全过）。

## Out of Scope

1. 移动端 `vault` 的 `nativePlugins` 静态库交叉编译与 Xcode/Gradle 工程接线（本 Spec 只要求核心模块做到零桌面壳依赖、纯 std 可复用，并在目录结构上分离 `core.zig` 与 `main.zig`）。
2. 非对称加密 / 密钥链集成（与 OS 钥匙串 `keychain` 插件联动留待后续 `keychain` 插件立项）、外部 SQL 后端存储后端、PBKDF2 等其他 KDF 算法支持。
3. 每次 `set` 的跨进程文件锁与并发合并（本阶段为单插件进程单活动会话顺序写模型，文档注明不支持多个应用进程同时打开写同一个保险库文件）。
4. 剩余其他 ~19 个官方业务插件的实现与打包下载 `targets`（后者由 Spec B 负责）。

## Further Notes

- `vault` 采用“会话内缓存派生 key、每次写盘生成新随机 nonce”的设计：既避免了把明文口令留在内存里，又避免了每次 `set` 都跑 Argon2（约 19 MiB×2 次迭代）带来的性能开销。Argon2 只在 `create`/`open` 时执行一次。
- 测试脚本中新增的 `vault` 测试会在 CI 每次 `zig build` 后真实执行编译好的 Zig 二进制，使 Zig 插件的 mock-host 覆盖达到与现有 Node 官方插件同等的外部行为回归强度。
- **实施完成记录（已落地验证）**：
  - 核心模块位于 `plugins/official/vault/src/core.zig`（纯 std），入口为 `plugins/official/vault/src/main.zig`（`plugin-kit` stdio，`core.zig` 与 `main.zig` 分离便于未来静态库复用）；`build.zig` 编译安装至 `zig-out/plugins/official/vault/bin/`，核心 5 组单测挂入 `zig build test` 全通过。
  - `zilt plugin test`（`zig-out/plugins/official/vault`）5 个契约用例全部通过；`zilt plugin check` 通过；`test-official-plugins.mjs` 新增 `testVault` 19 项端到端断言全部通过（含跨进程重开恢复、密文不含明文键值、篡改密文认证失败、权限最小化与源码裸文件/网络守卫）；索引与 README 更新为 11 个官方插件，`PLUGIN_API.md` 及四道门禁全部通过。
