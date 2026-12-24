# Zilt 0.13.x 攻击面清单与威胁表（外审准备，2026-12-24）

> 对应 [`ROADMAP.md`](../ROADMAP.md) 0.13.5；承接 [`AUDIT-2026-12.md`](AUDIT-2026-12.md)（0.11.6 基线内部自查）
> 与 [`ZILT.md`](../ZILT.md) §3 威胁模型。本文件是**内部预审与外审范围输入**，不是第三方审计结论。

| 字段 | 内容 |
|---|---|
| 基线 | `fa9e628`（0.13.4 已落地位）+ 0.13.5 预审整改 |
| 类型 | 攻击面清单 / 威胁表 / 残余风险登记 |
| 外部独立审计（R-7） | **未执行**（预算/委托未批，保持弹性项；不得宣称已外审） |

## 1. 信任边界与新增攻击面

| 边界 | 0.13.x 新增面 | 入口代码 | 控制 |
|---|---|---|---|
| B1 页面 ↔ 框架 IPC | 移动端 `mobile.dialog`（message/confirm/ask）、原生插件上下文（`UIViewController`/`Activity`）、`sql` 可选 `engine` | `src/zilt/mobile_dialog.zig`、`platform/ios/backend.zig`、`platform/android/*`、`sql_drivers.zig` | capability ACL、主线程派发、对话框 fail-closed（`DialogInProgress`）、驱动缺失显式报错不静默降级 |
| B2 框架 ↔ OS / 网络 | 移动 SQL / WS、MySQL/PG 纯协议驱动、模板图标原生加载 | `packages/mysql-driver`、`packages/postgres-driver`、`menu_icons.zig`、`platform/windows/menu.zig` | 参数化绑定、`https://`/ATS 策略、SCRAM-SHA-256 服务端签名校验、模板名白名单（拒绝 `..`/`\`） |
| B3 插件供应链 | 多源 registry、semver 范围 + `min_zilt`、ed25519 keyring 轮换与多签信封、`publish` 签名/sequence/防回滚、lock 来源摘要 | `src/tools/plugin_registry.zig`、`plugin_semver.zig`、`plugin_lock.zig`、`plugin_cli.zig` | 仅拉取失败回退；验签/索引解析失败**立即整体拒绝**；`verifyTransition` 四类防篡改；1.0 冻结 RPC 面不变 |
| B4 官方插件进程 | 10 个官方插件（新增 `markdown`/`crypto`/`cron`/`archive`/`diff`/`upload`）、确定性索引与 README 生成 | `plugins/official/**`、`scripts/gen-official-index.mjs`、`scripts/test-official-plugins.mjs` | 最小权限、宿主代理 `zilt/fs|http|settings`、源码守卫禁直连 `fetch`/`node:fs`/`node:http(s)`/`node:child_process`、路径净化、`INDEX.json --check` |
| B5 开发者 Agent MCP | `zilt mcp agent` 10 个生命周期工具（建项目/页面/组件/构建/运行/doctor/元数据/日志/截图）、`ZILT_AGENT_ROOT` 根边界、工具级 ACL、JSONL 审计 | `src/tools/cli.zig`、`scripts/agent-mcp.mjs`、`agent-mcp-core.mjs` | 不新增顶层冻结 CLI 命令；默认只读 4 工具；禁绝对路径/盘符/UNC/反斜杠/NUL/`..`；`resolveInside` 二次确认；外部命令 `spawnSync` 无 shell |
| B6 虚拟输入 / CDP | 10 个 `input.*` 工具、最小 RFC6455 CDP 客户端、`Input.*`/`insertText`/`Runtime.evaluate`/`captureScreenshot`、`input.sequence` 闭环 | `scripts/agent-input.mjs` | **默认关闭**（`ZILT_AGENT_VIRTUAL_INPUT=1` + 显式工具授权，`*` 不绕过）；仅 Windows 实装，其他平台 `NotImplemented`；`buildProbe` 用 `JSON.stringify` 防表达式注入；禁止嵌套 `input.sequence` |
| B7 开发态热重载 | `frontend/dev_state.js` 本地快照（tab/滚动/焦点/草稿） | `frontend/dev_state.js`、`src/tools/dev_state.zig`、`dev.zig` | 默认惰性（仅 `?zilt_dev=1`/dev 标记/已有快照）；不写入 `window.zilt` 冻结面；无 `innerHTML`；64KB/100 条/单值 4096 上限与键净化 |
| B8 桌面菜单/托盘 | `zilt:<name>` 8 个模板图标、`menu.show_menu`、`menu.set` 图标/模板图标 | `src/zilt/menu_icons.zig`、`menu_model.zig`、`platform/windows/menu.zig` | 模板名白名单、`LoadIconW` 系统资源号；`toJson` 仅序列化净化后的字段 |

## 2. 威胁表（STRIDE 视角）

| 编号 | 边界 | 威胁 | 影响 | 缓解控制 | 验证证据 | 残余风险 |
|---|---|---|---|---|---|---|
| T-01 | B3 | 攻击者篡改 registry 索引并把干净源放第二位，诱使回退绕过验签 | 供应链投毒、任意代码安装 | `loadMultiSources` 仅 `RegistryNotFound`/`RegistryFetchFailed` 回退；`SignatureInvalid`/`SignatureMissing`/`PubkeyInvalid`/解析失败整体拒绝 | `scripts/plugin-registry-e2e.mjs` 篡改硬拒绝用例；`plugin_registry.zig` 23/23 | 低（私钥泄露仍为根本风险，按密钥管理流程处理） |
| T-02 | B3 | 合法私钥重签但改写已发布版本 checksum / 删除版本 / sequence 回退 | 历史不可变性破坏、降级攻击 | `verifyTransition` 拒绝 `RollbackSequence`/`PluginRemoved`/`VersionRemoved`/`VersionTampered`；`publish` 写前自检 + `registry verify --prev` | `plugin-registry-e2e.mjs`（合法私钥重写历史被 `--prev` 拒绝）；`plugin_registry.zig` 单测 | 低（需 `--prev` 参照基线，registry CI 必须启用） |
| T-03 | B3 | 恶意 semver 范围导致复杂度爆炸 / 选到不兼容版本 | DoS / 运行崩 | 零分配范围编译器 `max_or_branches=16`/`max_comparators=24`；`min_zilt` 硬门槛 | `plugin_semver.zig` 3/3 + E2E `min_zilt=99.0.0` 跳过 | 低 |
| T-04 | B4 | 官方插件绕过宿主代理直连网络/文件系统/子进程 | 沙箱逃逸、权限扩张 | 静态源码守卫 + `test-official-plugins.mjs` 扫描 10 插件全部 `.mjs`；仅 1.0 冻结 RPC | `official plugins: all passed`；`INDEX.json --check` 确定性权限清单 | 中（守卫为源码级，非运行时 syscall 阻断；依赖 OS 沙箱 `strict`） |
| T-05 | B4 | Archive/Upload 插件路径穿越（`..`、盘符、反斜杠、NUL） | 越权读写 appData 外文件 | `validRelative` 统一拒绝；ZIP 条目去重与 store-only + CRC32；上传仅 HTTPS | `test-official-plugins.mjs` 负向用例 + `zilt-plugin.test.json` fixtures | 低 |
| T-06 | B4 | Markdown 渲染 XSS（`javascript:` URL / 原始 HTML） | 页面脚本注入 | 全量 HTML 转义；`safeUrl` 协议白名单；不安全链接置 `blocked:true, url:null` | `test-official-plugins.mjs` XSS 断言 | 低 |
| T-07 | B5 | Agent 工具越界写（绝对路径、`..`、UNC、符号链接） | 宿主机任意文件写入 | `validateRelative` + `resolveInside` 二次确认；`project.new` 禁止覆盖；`spawnSync` 无 shell | `test-agent-mcp.mjs` 10+ 越界路径/权限单测与 E2E | 中（符号链接 TOCTOU：vendored 复制跳过符号链接；后续可加 `realpath` 加固） |
| T-08 | B5 | 默认工具集过宽导致 Agent 意外写/执行命令 | 数据破坏 | 默认 ACL 仅 4 个只读工具；写工具需显式 `ZILT_AGENT_TOOLS` 授权；全调用 JSONL 审计 | `test-agent-mcp.mjs` 默认 ACL 拒绝写工具 | 低 |
| T-09 | B6 | 虚拟输入被未授权启用，模拟点击/键盘操作 | 越权 UI 操作 | 默认关闭双开关（`ZILT_AGENT_VIRTUAL_INPUT=1` + 工具 ACL）；`*` 不绕过；非 Windows 返回 `NotImplemented`；审计记录 | `test-agent-input.mjs` 开关与平台门控用例 | 中（一旦启用等同本机 GUI 自动化权限，需由调用方控制开关） |
| T-10 | B6 | `Runtime.evaluate` 表达式注入 / 嵌套 `input.sequence` 递归 DoS | 页面任意执行 / 栈溢出 | `buildProbe` 仅由固定模板 + `JSON.stringify` 构造；`validateCall` 拒绝非 `input.*` 与嵌套 `sequence` | `test-agent-input.mjs` + `test-agent-mcp.mjs`（预审整改新增嵌套拒绝断言） | 低 |
| T-11 | B7 | dev 状态快照注入（超大/非法键/未知版本） | 本地存储膨胀 / 恢复异常 | `src/tools/dev_state.zig` 与 JS 双层 schema/上限/键白名单；无 `innerHTML`；仅 dev 模式激活 | `dev_state.zig` 4/4 + `test-dev-state.mjs` | 低 |
| T-12 | B1/B2 | 移动对话框 dismiss 竞态 / 原生上下文路由错乱 | 功能失效 / 错窗 UI | 有界 `NSRunLoop` 排空（fail-closed `DialogInProgress`）；按调用 webview 路由上下文；旧 ABI shim 保留 | iOS `51351150073` / Android `51345814877` 模拟器断言 | 中（V-1 真机验证仍暂缓） |
| T-13 | B2 | MySQL/PG 认证降级或协议伪造 | 凭据泄露 / 数据篡改 | `caching_sha2_password` 全量 auth 非 TLS 明确拒绝；SCRAM 服务端 `v=` 常量时间校验 + nonce 扩展校验；错误原样上抛 | `mysql-driver` 6/6、`postgres-driver` 7/7 单测 | 低（PG v1 明文 TCP 需 `sslmode=disable` 明示） |
| T-14 | B8 | 模板图标名穿越 / 错误系统资源 | 加载任意路径图标 | `fromPath` 白名单 8 名并拒绝 `/`、`\` | `menu_icons.zig` 单测 + `menu_model.zig` JSON 快照测试 | 低（macOS/Linux 真机图标渲染暂缓） |

## 3. 预审整改记录（0.13.5）

| 编号 | 严重度 | 发现 | 处置 | 状态 |
|---|---|---|---|---|
| PRE-0135-01 | Low | `input.sequence` 的 `steps` 允许 `input.sequence` 自身，理论上可构造嵌套递归 | `agent-mcp-core.mjs` 与 `agent-input.mjs` 双层拒绝嵌套 `input.sequence`；`test-agent-mcp.mjs` 增断言 | **已关闭** |
| PRE-0135-02 | Medium | Windows runner 无统一 LF 检出导致 `check-plugin-api` 与官方索引漂移，且 PowerShell 多命令步骤静默吞掉首条失败 | `.gitattributes` `* text=auto eol=lf`；Windows CI 逐步显式检查退出码；`--check` 前归一 CRLF | **已关闭（0.13.2/0.13.3 同批推送）** |
| PRE-0135-03 | Info | 旧 `docs/security/AUDIT-2026-12.md` 威胁表未覆盖 0.13.x 新面 | 本表 + 证据包归档，明确 R-7 / V-1 仍开放 | **已关闭（文档对齐）** |

## 4. 外审建议范围与残余风险

- **建议外审范围**：B3 多源 registry 验签/防回滚、B4 官方插件最小权限与源码守卫、B5/B6 Agent MCP 与虚拟输入根边界/ACL/默认关闭开关、B1/B2 移动 SQL/WS/dialog/原生上下文与 MySQL/PG 驱动、更新链复核。
- **仍开放风险**：`R-7`（独立外部安全审计未执行，预算/协调待批）、`V-1`（macOS / Linux / iOS 真机验证暂缓）、`R-8`（OS 沙箱不可用时 auto 降级 cooperative）、`T-07/T-09` 的系统性残余（需调用方正确配置根与开关）。
- 证据索引见 [`EVIDENCE_PACK_0.13.md`](EVIDENCE_PACK_0.13.md)。
