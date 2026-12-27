# v0.13.x 验收清单（2026-12-23 起）

> 对应 [`ROADMAP.md`](ROADMAP.md) 的 v0.13.x 表。
> 纪律：只勾选有**命令输出 / CI 断言 / 单测**证据的项；模拟器 / emulator CI 可验证的移动端项正常验收，
> 需 macOS / Linux / iOS **真机**验证与社区运营类项不纳入本清单。

## 通用门禁（每个切片完成时都要过）

- [x] `zig build` 通过；`zig build check-docs` / `check-governance` / `check-plugin-api` 全绿
- [x] `zig build test` 工具测试（`src/tools/tests.zig`）全部通过；主测试套件无新增失败（本机仅剩 0.12.4 起既有 `platform.windows.appcontainer` D: 盘 ACL 失败，非本次改动引入）
- [x] 移动端交叉编译 `zig build mobile-ios-lib`（3 ABI）通过（本切片触及 `src/zilt/platform/ios/backend.zig` 的 0.12.2 dismiss 竞态修复）
- [x] 冻结面未破坏：`frozen_cli_commands` 仍为 14（只在既有 `plugin` 子命令下扩展子参数与 `registry` 子命令），`interface.zig` 能力枚举未变

## 0.13.0 插件生态 I：多源 registry 与发布链

**功能**
- [x] 多索引 `ZILT_PLUGIN_REGISTRIES`：优先级 / 去重 / 回退
  - `src/tools/plugin_registry.zig`：`registries_env` 常量、`parseSources`（`;` 或换行分隔；`loc|pubkey` 按源钉公钥；按 `loc` 去重保留首个优先级；未配置或全空回退 `ZILT_PLUGIN_REGISTRY` 再回退默认地址）、`mergedFind`（首个声明源胜出）、`mergedSearch`（跨源合并并按名去重）、`LoadedSource`（含 `index_sha256` 索引字节摘要与 `key_fingerprint`）。
  - `src/tools/plugin_cli.zig`：`loadMultiSources` + `loadOneRegistry` —— `RegistryNotFound` / `RegistryFetchFailed` 拉取失败回退下一源；`SignatureInvalid` / `SignatureMissing` / `PubkeyInvalid` / JSON 或 v2 字段校验失败**立即整体拒绝、不回退绕过**。`search` / `info` / `add` / `update` 全部走多源。
- [x] 版本约束解析（semver 范围 + `min_zilt` 硬门槛）
  - 新模块 `src/tools/plugin_semver.zig`（纯逻辑零分配）：支持精确 `=`、`^`（含 `0.x` 规则）、`~`、比较子 `>=`/`<=`/`>`/`<` 空格或逗号交集、`||`/`|` 并集、部分版本 `1`/`1.2` 与 `x`/`*` 通配、闭区间连字符 `A - B`；复杂度上限保护。
  - `Plugin.pickConstraint(range, current_zilt)` 同时过滤范围与 `supportsZilt` `min_zilt` 硬门槛并取最高兼容版；`pick(want)` 保持精确优先，仅在精确未命中且为合法范围时回退范围匹配（向后兼容）。
  - `add` 区分 `min_zilt` 拒绝（保留 `需要 Zilt >= ...` 文案）与范围未命中、非法约束；`update` 默认在 lock `constraint` 内选最高兼容版且非显式 `--rev` 时拒绝降级（`RollbackVersion`）。
- [x] 索引验签链（ed25519，公钥轮换）
  - `verifyKeyring` / `parsePubkeys` / `parseSignatures`：`ZILT_PLUGIN_REGISTRY_PUBKEY` 支持多把公钥（逗号/分号/空白分隔）构成轮换重叠窗口，任一受信公钥验证通过即接受并返回命中公钥 sha256 前 8 字节 hex 指纹（`VerifyOutcome`）。
  - `.sig` 兼容裸 hex/base64 单签名，新增多签信封 `{"version":1,"alg":"ed25519","signatures":[...]}`；`signRegistryHex` / `signRegistryMulti` 支持 32 字节种子单签与多签（与 `zilt-keygen` 种子编码一致，签名可被 Node `crypto.verify` 标准验证）。
- [x] `plugin publish` 产出索引条目 + CI 自动生成 / 验签 / 防回滚
  - `publish` 新增 `--sign-key <seed|file>`（或环境 `ZILT_REGISTRY_SIGN_KEY` / `ZILT_SIGN_KEY`）原子写 `<registry>.sig`；未签名但存在旧 `.sig` 时打印过期警告。`--sequence <n>` 显式单调序号（必须 > 既有非零值），既有 `sequence` 非零时自动 `+1`；`render` 在 `sequence > 0` 时输出 `"sequence"`，为 0 时省略以保持旧输出不变。
  - `verifyTransition(prev, next)` 纯函数：拦截 `RollbackSequence`（序号回退）、`PluginRemoved`（插件删除）、`VersionRemoved`（旧版本删除）、`VersionTampered`（已发布版本 `checksum`/`rev` 或 `repo` 被改写）。`publish` 写前自检 + `plugin registry verify --prev` 供 registry CI 独立门禁。
  - 新增 `zilt plugin registry verify`（`--pubkey` / `--sig` / `--prev` / `--require-signature` / `--json`）与 `zilt plugin registry sign`（`--key` / `--out`），均返回明确退出码 0/1/2。
- [x] `plugins.lock.json` 记录来源与摘要
  - `lock.Plugin` 新增可选字段 `version`、`registry`、`registry_sha256`（索引原始字节 sha256 hex）、`registry_key`（验签命中公钥指纹 hex）、`constraint`；`render` 仅在非空时按固定顺序追加（未使用新特性的旧 lock 渲染逐字节不变），`parse` 缺省补 `""`。
  - `writeLockEntry` 在 `addFromRegistry` 与 `updateOne` 写入来源摘要与约束；`plugin verify` 保持离线并增加 `version_mismatch` 比对。
- [x] 附带修复（同源真实 bug）：
  1. `plugin add` / `update` / `publish` 树哈希一致性：`git checkout`（非 HEAD rev 或 detached）此前未带 `-c core.autocrlf=false`，在全局 `core.autocrlf=true` 机器上二次 checkout 会把变更文本转 CRLF，造成 publish 权威 LF 树哈希与 add clone 后哈希不一致。三处 `checkout` 全部统一带 `-c core.autocrlf=false`。
  2. 0.12.2 iOS 消息对话框 dismiss 竞态：`finishDialog` 先清 `pending_dialog` 再异步 dismiss `UIAlertController`，`presentedViewController` 尚未释放时紧邻下一对话框报 `DialogInProgress`（iOS run `51345814793` 实测 `a3` 触发、汇总 `dialog ok=false`）。修复：`presentDialog` 在 `pending_dialog == null` 且有残余 `presentedViewController` 时做有界主线程 `NSRunLoop` 排空（30×0.05s，最多 1.5s，释放即退出），超时仍返回 `DialogInProgress`。

**验证**
- [x] 多源 / 验签 / 回滚 / 版本约束单测
  - `plugin_semver.zig` 3/3 通过（精确/通配/部分、caret/tilde 边界、比较子/并集/连字符区间）。
  - `plugin_registry.zig` 新增 4 项测试通过（连同原有共 23 项全过，含 import 联动）：`pickConstraint` 范围+`min_zilt` 与 `pick` 向后兼容；keyring 重叠轮换 + 多签信封仅持新/旧单钥均通过 + 内容篡改/缺签名拒绝；`sequence` 渲染解析 + `verifyTransition` 四类拒绝；`parseSources` 去重/优先级/回退/内联公钥 + `mergedFind`/`mergedSearch` 去重。
  - `plugin_lock.zig` 新增 1 项通过（共 5 项全过）：来源字段往返 + 旧 lock 格式逐字节不变。
  - `plugin_cli.zig` 新增 `parsePublishArgs` `--sign-key`/`--sequence` 解析与拒绝非法值单测通过；`zig build test` 工具测试二进制全绿。
- [x] 临时 registry 端到端 add / update / search / verify
  - 新脚本 `scripts/plugin-registry-e2e.mjs`（跨平台、只用 Node 内建模块 + 本地 git，不联网）本地运行 **ALL PASS**（40+ 断言），并已接入 `.github/workflows/ci.yml`（Windows job 与 Linux GTK4 job 的 `Multi-source registry & publish chain E2E (v0.13.0)` 步骤）。
  - 覆盖：publish 1.0.0→1.1.0→2.0.0 严格递增与 `sequence` 1→2→3 自动递增、`--sequence 2` 回退拒绝、自动 `.sig` 被 Node `crypto.verify` 标准验证；缺失首源拉取回退 + A/B 优先级切换下同名 `alpha` search 去重且 `registry` 来源正确；多签信封下仅配新公钥 `pk2` 的 `search` 验证通过；`add alpha@^1.0.0` 安装 1.1.0 且 lock 五个来源字段值精确匹配（含 `registry_sha256` 与 pk1 指纹）；`plugin verify` 通过；约束内 `update` 从 1.1.0 升 1.2.0（不跳 2.0.0）且 verify 通过；`min_zilt=99.0.0` 的 1.3.0 被自动跳过改选 1.2.0、显式 `alpha@1.3.0` 被拒并含 `需要 Zilt`；`^99.0.0` 与 `^^1` 被拒。
- [x] 篡改索引或条目被拒
  - E2E 实测：① 已签名 `registry.json` 改动一个插件名但 `.sig` 不变 → 即使把干净的源 B 放在第二源，`search` 与 `add` 仍**硬拒绝**（`SignatureInvalid`）且不静默回退源 B，`registry verify` 同样拒绝；② 用**合法私钥**重签但被改写的 1.1.0 `checksum` 索引 → 单独验签通过（证明确实重签有效），`registry verify --prev` 报 `VersionTampered` 拒绝；③ 合法签名但 `sequence` 改回 1 → `verify --prev` 报 `RollbackSequence`；④ 删除 1.1.0 版本并重签 → `verify --prev` 报 `VersionRemoved`；⑤ `1.2.0` 条目填 1.1.0 的 `checksum` → `add` 报 `checksum 不匹配` 且不落盘；⑥ Node 独立复算工作树树哈希与 publish `checksum` 一致。
- [x] 远端 CI 取证（推送后回填 run ID 与结论）
  - 推送提交 `0bd2091d04e1e9f30ec0f2945577f20d40953881`（Git Data API 推送后 commit SHA 与本地完全一致）。
  - 主 CI run `51351149813`：最终 **completed/success**（第 2 attempt 仅重跑失败的 GTK3 legacy job 后收口）。Windows `Build / Test / Smoke (Windows)` 与 Linux GTK4 `Build / Test / Smoke (Linux GTK4)` 均 success，两者的 `Multi-source registry & publish chain E2E (v0.13.0)` 步骤均为 **success**（Windows ARM64 cross/native、Linux arm64 QEMU、Standalone packages E2E 等全部 success）。注：首跑 Linux GTK3 legacy 的 `Smoke` 在 98 项中 97 项通过、仅 `plugin` 因测试插件子进程被外部 SIGKILL（`demo.log` 连续 `killed signal=9` 4 次 → restart budget exhausted → `PluginDisabled`）失败；与本次改动无关（未改桌面插件宿主代码、GTK3 job 未运行本切片脚本），`gh run rerun --failed` 后该 job 一次通过。
  - iOS run `51351150073`：一次排到 `macos-15` runner 无重试，**completed/success**（16/16 步骤全过）。`Assert logs` 同时断言通过：`[ios] dialog api=true`、`[ios] dialog ok=true`、`[ios] dialog presented kind=ask`、`[ios] dialog auto kind=ask token=ok:Zilt-Ask`、`[ios] dialog done kind=confirm ok=true confirmed=false cancelled=true`（验证 0.12.2 修复）与 `[ios] nativeCtx ok=true legacyOk=true`、`[ios] sql ok=true`、`[ios] ws ok=true`（0.12.3 / 0.12.5 移动回归再确认）。
  - macOS run `51351149868`：**completed/success**。

## 0.13.1 插件生态 II：官方插件精选集

**功能**
- [x] 官方插件增至 10 个（原 4 + 新 6：`markdown` / `crypto` / `cron` / `archive` / `diff` / `upload`），均为 manifest v2 + MCP stdio 入口 + 最小权限 + 宿主代理（纯计算 4 个零权限；`archive` `fs: appData/**`；`upload` `fs: appData/**` + `http: https://**`）；不新增/修改 1.0 冻结反向 RPC 面（动态 OS keyring / process-manager 需扩展冻结 RPC，明确不越界）。
- [x] 统一权限清单 / 测试模板 / README 生成：`scripts/gen-official-index.mjs` 从 10 份 manifest 确定性生成 `plugins/official/INDEX.json`（schema 1，按名排序含 commands / permissions）、`plugins/official/README.md` 目录与每插件 README；`--check` 逐字节比对不写盘，已接入 CI（Windows + Linux GTK4 的 `Official plugin catalog & index check (v0.13.1)` 步骤）。

**验证**
- [x] 每个插件带 `zilt-plugin.test.json` 与 mock-host 测试
  - `zig-out/bin/zilt.exe plugin check plugins/official/<name>` 6/6 全过；`node packages/plugin-sdk-ts/bin/zilt-plugin-test.mjs` 对 7 个有 imports 的插件（`archive` 2、`backup` 1、`cron` 3、`crypto` 3、`diff` 2、`markdown` 3、`upload` 3）全部通过；顺带修正原 `backup` fixture 精确错误串。
  - `scripts/test-official-plugins.mjs` 扩展为动态发现全部 10 个官方插件：4 个原有插件回归全过 + 6 个新插件 mock-host 全命令端到端（含 ZIP 二进制魔数/中央目录/CRC32 `d0e0396a` / `8f910463`、分块上传偏移与内容重组、SHA-256/HMAC 标准向量、cron UTC 确定性、Markdown XSS 拦截、LCS 统一 diff）+ 10 插件源码守卫全部通过 → `official plugins: all passed`。
- [x] 源码守卫禁直连 `fetch` / `node:fs` / `node:http(s)` / `node:child_process`；`zig build gen-plugin-api` 重建 `docs/PLUGIN_API.md` §9 官方插件索引（10 行），`zig build check-plugin-api` 一致通过。
- [x] 远端 CI 首轮取证与 Windows CRLF 根因修复（复跑 run ID 待回填）
  - 提交 `f3b41c7` 首轮 CI `51590310455`：Linux GTK4 的 `Official plugin catalog & index check (v0.13.1)` **success**，Windows 失败且暴露系统性根因：Windows runner 在 `.gitattributes` 未统一行尾时按全局 `core.autocrlf=true` 将文本检出为 CRLF，导致 `gen-official-index.mjs --check` 与 `zig build check-plugin-api` 的逐字节比对均报漂移；且 Windows 默认 PowerShell 多命令步骤不因首条失败中止，`check-plugin-api` 漂移被静默吞掉。
  - 修复：`.gitattributes` 增设 `* text=auto eol=lf`（二进制显式标注），Windows CI `Docs & governance checks` 与 `Plugin v2 checks` 逐步显式 `if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }`，`gen-official-index.mjs --check` 对比前归一 CRLF→LF（生成物保持 LF）。修复随 0.13.2 / 0.13.3 同批推送复验。
- [x] 远端 CI 复跑取证（修复后全绿）
  - 提交 `05f1579` CI `51595623371`：**completed/success**（attempt 1），Windows 与 Linux GTK4 的 `Official plugin catalog & index check (v0.13.1)`、`check-plugin-api` 与 `Plugin v2 checks` 全部 success —— `.gitattributes` LF 统一与 PowerShell 逐步退出码检查生效。
  - 提交 `e0038b1`（最终 HEAD）CI `51598925897`：**completed/success**（attempt 1），Windows 与 Linux GTK4 全部 v0.13.0–v0.13.5 新增步骤均 success。

## 0.13.2 Agent 驱动 I：项目生命周期工具面

**功能**
- [x] 冻结兼容：`zilt mcp agent` 挂在既有顶层 `mcp`（`frozen_cli_commands` 仍为 14，`commands.metadata` 在 CI 断言中同源核对）；`src/tools/cli.zig` 透传 Node MCP stdio 服务端 `scripts/agent-mcp.mjs`，支持 `ZILT_AGENT_SCRIPT` 覆盖。
- [x] 10 个生命周期工具 + 统一 `{ok,tool,data,error}` schema + 工程根边界（`ZILT_AGENT_ROOT`，禁绝对路径/盘符/UNC/反斜杠/NUL/`..`）+ 工具级 ACL（`ZILT_AGENT_TOOLS`，默认仅 4 个只读）+ JSONL 审计（`<root>/.zilt-agent/audit.jsonl`）。

**验证**
- [x] `scripts/test-agent-mcp.mjs`：核心单测 30+ 断言（ACL/越界路径/schema/审计/initialize）+ MCP stdio 端到端（建项目、模板占位符替换、页面与组件脚手架、`zig build --help`、`zilt doctor --json`、`shot` dry_run、5 类越界/覆盖拒绝、默认只读 ACL 拒绝与 `zilt mcp agent` CLI 透传）→ `agent-mcp: all passed`。
- [x] 远端 CI 取证：CI `51595623371`（`05f1579`）与最终 HEAD CI `51598925897`（`e0038b1`）中 Windows / Linux GTK4 的 `Agent MCP lifecycle E2E (v0.13.2)` 均 **success**。

## 0.13.3 Agent 驱动 II：虚拟输入与闭环验证

**功能**
- [x] 10 个 `input.*` 工具：自实现最小 RFC6455 WebSocket 客户端（`scripts/agent-input.mjs`，零外部依赖）→ Windows CDP `Input.dispatchMouseEvent` / `Input.insertText` / `Input.dispatchKeyEvent` / `Runtime.evaluate` / `Page.captureScreenshot`；`input.sequence` 联动截图与断言形成「操作 → 截图 → 断言」闭环。
- [x] 默认关闭开关 `ZILT_AGENT_VIRTUAL_INPUT=1` 且 `ZILT_AGENT_TOOLS` 显式授权（`*` 不绕过）；非 Windows 返回 `NotImplemented`；每次调用写入同一 JSONL 审计。

**验证**
- [x] `scripts/test-agent-input.mjs`：本地 mock CDP WebSocket 服务端 + 闭环 E2E（真实帧收发、点击/输入/拖拽/按键/滚动/等待/断言、PNG 截图落盘与魔数、审计成功与 `AssertionFailed`、开关与平台门控）→ `agent-input: all passed`。
- [x] 远端 CI 取证：CI `51595623371`（`05f1579`）与最终 HEAD CI `51598925897`（`e0038b1`）中 Windows / Linux GTK4 的 `Agent MCP virtual input E2E (v0.13.3)` 均 **success**。

## 0.13.4 体验收口

**功能**
- [x] 热重载状态保留：`frontend/dev_state.js`（默认惰性，仅 `?zilt_dev=1` / `window.__ZILT_DEV_STATE__` / 已有快照激活；`src/tools/dev.zig` 在 `zig build dev` 注入 `ZILT_DEV_STATE=1` 与 `?zilt_dev=1`），保存/恢复 tab、滚动位置、焦点与光标、输入草稿；64KB / 100 条 / 单值 4096 上限与键净化；不触碰 `window.zilt` 冻结 46 项顶层面。
- [x] 菜单 / 托盘对齐 Tauri 2.13：`src/zilt/menu_icons.zig` 8 个 `zilt:<name>` 模板图标（app/file/folder/info/warning/error/help/shield）映射 Windows `IDI_*`、macOS `NSImageName`、Linux GTK 图标名；Windows `loadMenuBitmap` 实装原生加载；`menu.show_menu` 别名、`menu.set` 支持图标 / `template_icon` / `role` 运行时更新，`menu.list` 输出 `icon` / `template_icon`；macOS / Linux 仅编译对齐（真机验证暂缓）。

**验证**
- [x] `zig test src/tools/dev_state.zig` 4/4 通过；`zig build test` 657/660 通过 / 2 skip / 仅 1 个既有 AppContainer D: ACL 失败（无新增失败）；`zig build check-docs` / `check-governance` / `check-plugin-api` 全绿。
- [x] `node scripts/test-dev-state.mjs` DOM 桩 E2E 全过（生产惰性、dev 保存→重建恢复 tab/滚动/草稿/焦点/光标、超大草稿拒绝收录、未知版本拒绝），已接入 Windows / Linux GTK4 CI。
- [x] 远端 CI 取证：CI `51598316798`（`fa9e628`）与最终 HEAD CI `51598925897`（`e0038b1`）中 Windows / Linux GTK4 的 `Dev hot-reload state E2E (v0.13.4)`、`Unit tests` 与 `check-docs`/`check-governance` 均 **success**；同批 iOS `51598316832`、Android `51598316796`、macOS `51598316792` 均 **success**（attempt 1）。

## 0.13.5 外审准备（R-7 前置）

**功能**
- [x] 攻击面清单与威胁表：`docs/security/THREAT_MODEL_0.13.md`（B1–B8 信任边界、T-01–T-14 威胁与证据索引、R-7/V-1/R-8 残余风险）。
- [x] 证据包：`docs/security/EVIDENCE_PACK_0.13.md`（审计范围、构建产物签名校验清单、能力/官方插件/Agent 权限矩阵、依赖与 SBOM 清单、预审门禁清单），如实声明未做第三方外审与未生成最终发行签名包。
- [x] 内部预审整改：`PRE-0135-01` 禁止嵌套 `input.sequence` 递归（`agent-mcp-core.mjs` + `agent-input.mjs` 双层拒绝 + 断言）；`PRE-0135-02` Windows CRLF 行尾与静默吞错根因修复；`PRE-0135-03` 威胁表对齐 0.13.x 新面。

**验证**
- [x] `node scripts/check-security-evidence.mjs --json`：`ok:true`（10 官方插件、6 Zig 独立包、冻结 46/14/6/10/3、源码守卫、R-7 诚实标注全过），已接入 Windows / Linux GTK4 CI。
- [x] `node scripts/test-agent-mcp.mjs` 新增嵌套 `input.sequence` 拒绝断言后仍 `all passed`。
- [x] 远端 CI 取证：CI `51598925897`（`e0038b1`）与最终 HEAD CI `51606239089`（`260588c`）中 Windows / Linux GTK4 的 `Pre-audit security evidence check (v0.13.5)` 均 **success**；最终 HEAD macOS `51606239185` 亦 **success**（attempt 1）。

## 0.13.6 独立外部安全审计（R-7 弹性项）

**收尾准备（已落地）**
- [x] 审计运行手册 `docs/security/AUDIT_RUNBOOK_0.13.md`：启动条件、B1–B8 范围、可复现自检命令、证据索引、发现受理/修复/归档规范、0.13.6 退出标准与「禁止虚假外审声明」红线。
- [x] `scripts/audit-selfcheck.mjs`（默认 static / `--json` / `--full`）：校验证据文档存在性、禁止「已通过外部审计」类虚假表述（含否定语境豁免）、`agent-input.mjs` / `agent-mcp.mjs` / `dev_state.js` 静态安全约束、R-7 未执行标注；输出 `external_audit: "not_executed"` 与 1.0 阻塞项 R-7/V-1/G-1（2026-12-26 审计执行后扩展为 `r7_audit_execution: "completed_internal"`、`r7_status: "third_party_not_commissioned"`、`version: "1.0.0"` 与整改回归守卫）。本地全过（当前 static 47 项 / `--full` 52 项，均 0 失败），已接入 Windows / Linux GTK4 CI（`Audit readiness self-check (v0.13.6)`）。
- [x] 1.0 发布就绪清单草案 `docs/RELEASE_1.0_CHECKLIST.md`：R-7 / V-1 / G-1 阻塞项与版本 bump、全量门禁、产物与公告清单（**未 bump，`build.zig.zon` 仍为 0.10.9**）；`SECURITY.md` / `docs/GOVERNANCE.md` / `docs/ZILT.md` 文档索引同步。

**审计执行（2026-12-26 按运行手册执行）**
- [x] 深度安全审计执行与整改闭环：`docs/security/AUDIT-2026-12-26.md` 记录 11 项发现（1 项功能契约、4 Medium、6 Low）全部修复并带回归断言；无开放 Critical/High；`audit-selfcheck --full` 静态 22 项/全量 27 项均通过（详见 `docs/ACCEPTANCE_v1.0.md`）。
- [x] 1.0.0 版本 bump 与发布门禁验证完成（`build.zig.zon` / `src/project.zig` / `npm` → 1.0.0；`PLUGIN_API.md` 重建；详见 `docs/RELEASE_1.0_CHECKLIST.md` 与 `docs/ACCEPTANCE_v1.0.md`；**2026-12-27 已发布 tag `v1.0.0` + GitHub Release（Windows x64 未签名 setup.exe/zip 附件；macOS/Linux 公证包未随附件分发）**）。
- [ ] 独立第三方认证外审与报告归档：**未委托 / 未执行**（R-7 如实保留；本次为非第三方深度审计，不虚称外审；第三方报告 `docs/security/AUDIT-*.md` 待后续委托）。
- [x] 远端 CI 取证：提交 `bf52391` 的主 CI `51804533362`（Windows / Linux GTK4 的 `Audit readiness self-check (v0.13.6)`、`Pre-audit security evidence check (v0.13.5)`、`Unit tests` 均 success）与 macOS `51804533351` 均 **success**（attempt 1）；最终 1.0.0 提交 CI 证据见 `docs/ACCEPTANCE_v1.0.md`。
