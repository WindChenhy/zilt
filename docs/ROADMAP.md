# Zilt 版本规划（v0.10.x ~ v1.0.x）

> 本文件承接 2026-12 的对标结论（见 [`COMPARISON_TAURI2_WAILS3.md`](COMPARISON_TAURI2_WAILS3.md)），
> 把 P0–P2 差距落到具体版本切片。
>
> 分支约定：
> - **v0.10.x 只做收口**：缺陷、文档、合规、CI 门禁。**不新增能力枚举**（`interface.zig` 不变或只补登记）。
> - **v0.11.x 是 1.0 前最后一个 minor**：承接能力面扩展，每个切片遵守「接口先定 → 两端对等 → CI 硬断言 →
>   清单与 §2.8 同步」。
> - v0.11.6 已完成 1.0 治理（API 冻结）；v0.12.x ~ v0.13.x 已全部收口，**1.0.0 已于 2026-12-27 发布（tag `v1.0.0` + GitHub Release）**
>   （仅追加式扩展，遵守冻结语义与弃用窗口；独立第三方认证外审仍未委托，如实披露为 R-7 残余；Windows 附件未签名、macOS/Linux 公证包未随附件分发）。
> - **只排可验证项**：需要 macOS / Linux / iOS **真机验证**的能力本阶段不排期（模拟器 / emulator CI
>   可验证的移动端能力正常排期）；**社区运营 / 多语言翻译**不排期。
> - **v1.0.x 为 1.0 之后的补丁线**：只做平台一致性、发布链硬化、自动化与安全强制力补齐，遵循 1.0.0 冻结面（仅追加式/补齐平台实现，不破坏冻结 API）；**真机验证（V-1，当前无真机）与第三方独立外审（R-7，需外部委托）不纳入实施**，社区/生态类差距按约定忽略。
- 规划日期：2026-12-21（2026-12-27 新增 v1.0.1 切片）。

## v0.10.x（收口）

| 版本 | 状态 | 主题 | 内容 | 验收 |
|---|---|---|---|---|
| **0.10.10** | ✅ 已落地 | 文档漂移收口 | README / `docs/ZILT.md` 同步 iOS 多窗口事实；移动端登记 `.multi_window`（两端 22→23）；§2.8 补边界 | `zig build test` 绿（含移动端双向防漂移契约）；README 数字与 `interface.zig` 一致 |
| **0.10.11** | ✅ 已落地 | 去掉 iOS 私有 API（P0） | 模板加 `ZiltScene.swift`，`build.sh` 走 `swiftc` 编译并链接；私有初始化器降级为旧环境兜底 | iPad CI 绿（run 49133894234）+ `scene activation via Swift shim` 出现两次（id=2/3） |
| **0.10.12** | ✅ 已落地 | 窗口边界收口 | `scenes` / `wins` 表满（8）时 `create` 返回显式 `WindowLimitReached` 而非静默；关闭释放后按最小空闲 id 复用（`window_table.zig`） | 新增单测覆盖表满路径；iPhone / iPad CI 各一条断言 |
| **0.10.13** | ✅ 已落地 | 文档数字自动校验 | README 能力计数、§2.1 / §2.7 数字由 `interface.zig` 校验（`zig build check-docs`；CI 已接入） | 故意改错一个数字 → CI 红 |

## v0.11.x（能力面）

| 版本 | 状态 | 主题 | 内容 | 验收 |
|---|---|---|---|---|
| **0.11.0a** | ✅ 已落地（Android run 49287378652 / iOS run 49291394315） | 移动端系统能力 I：条码扫描（P0） | 新枚举 `barcode`；iOS `AVCaptureMetadataOutput`，Android CameraX + ML Kit bundled；`mobile.barcode.scan()` → `mobileBarcode` | `[ios] barcode api=true probe=err:*`、`[android] barcode api=true`（CI）；真机手测清单 |
| **0.11.0b** | ✅ 已落地（同上两次运行） | 移动端系统能力 I：NFC NDEF 读 + 写 | 新枚举 `nfc`；iOS `NFCNDEFReaderSession`（需 entitlement + `NFCReaderUsageDescription`），Android `NfcAdapter` reader mode；`mobile.nfc.read/write()` → `mobileNfc` | 无 NFC 硬件时返回 `NfcUnavailable`；真机验证读/写 |
| **0.11.1** | 部分落地（P0） | 移动端系统能力 II：远程推送 | `window.zilt.mobile.push.register({foreground})` → `pushNotification` 事件；iOS APNs（权限 → registerForRemoteNotifications → token hex）与 Android FCM（POST_NOTIFICATIONS → Firebase token；未配置 google-services → `PushUnconfigured`）；错误码 `PushPermissionDenied` / `PushNotRegistered` / `PushTokenUnavailable` / `PushInProgress`；前台策略 banner/none；`ZiltMessagingService` 收消息/刷新 token | 模拟器断言 push API 注入与错误码；**真机验收（APNs entitlement / google-services.json 收推送）待跑** |
| **0.11.2** | ✅ 已落地（Android run 49305490973 / iOS run 49298219448） | 真机开发回路 | `zilt mobile run`：构建 → 设备发现 → 安装 → 启动 → 日志流；`--dev-url` 注入壳工程（Android `adb reverse` + `ziltUrl`，iOS `-ZiltDevURL` + `.local`）；`--no-build` / `--dry-run` | CI 用 `--dry-run` 断言命令序列；真机安装/热重载手测 |
| **0.11.3** | 部分落地（P1） | 强制隔离 | **Windows AppContainer 已落地**：插件进程走 `CreateAppContainerProfile` + `CreateProcessW` SECURITY_CAPABILITIES，插件目录 Modify / 解释器目录 RX / 受控环境块，越权直接 syscall / 未授权 fs 由内核拒绝（负向测试）；`strict` 下 Windows 不再拒载；Linux bwrap / macOS sandbox-exec 强制路径沿用；插件宿主仍保留协作式代理（无 OS 沙箱平台 auto 降级 cooperative） | 负向测试：AppContainer 内读取插件目录外文件被拒绝、Node 解释器可启动；`sandboxMode` 如实上报 `appcontainer`/`bwrap`/`sandbox-exec`/`cooperative` |
| **0.11.4** | ✅ 已落地（Windows 冒烟；Linux 实现编译对齐；macOS / iOS / Android 编译对齐，真机验证暂缓） | 多 webview 细粒度 | `webview.new_window` 四态 + `onNewWindow` 策略钩子（异步决策、缺省/5s 超时 fail-closed deny；hook 不持 deferral 防 `window.open` 死锁）；子 webview per-webview UA / 浏览器加速键（Windows Settings2/3；Linux UA 生效、加速键仅记录）、`reparent`（Win SetParent / Linux GtkOverlay）、独立 CDP（`webviewsCdp` 事件与主 `webviewCdp` 隔离；Linux NotSupported）；isolation 下子 webview 同步注入隔离标记/iframe 路由 | Windows 冒烟四项：`c-wnhook`（window.open deny/allow/fail-closed）、`c-wvua`、`c-wvreparent`（reparent + eval/子页 invoke/`ctx.window_id` 事件路由）、`c-wvcdp`；单测覆盖决策解析/参数映射/ABI；Linux/macOS/iOS/Android 编译对齐（无真机验证） |
| **0.11.5** | ✅ 已落地（Windows 验证；macOS / Linux 真机验证暂缓） | 命令内省与检查器 | `__zilt.commands.metadata` 运行时内省（单测含 codegen 同源断言）；`zilt shot` CLI 截图（Windows：启动应用 → 导航完成延时 → CDP `Page.captureScreenshot` → PNG 校验/落盘，退出码 0/非 0；macOS/Linux CLI 明确返回未实装）；DevTools 元素检查器 `window.zilt.inspector`（页内点选高亮 + 布局/源码位置/无障碍告警，`open/close/active/report/inspect/pick`；纯运行时 JS 全平台注入，Windows 冒烟 `c-inspect` 验证） | CLI 截图产物进 CI artifact（Windows `zilt shot`）；内省结果与 codegen 一致；冒烟 81 项含 `c-inspect` |
| **0.11.6** | ✅ 已落地（治理/冻结/弃用/CVE/内部自查归档；独立外部审计为 R-7 弹性项，未执行） | 1.0 治理 | **API 冻结**：`src/zilt/governance.zig` 冻结面（能力 77 / runtime 46 / CLI 14 / WML 6 / 插件字段 10 / RPC 3）+ `zig build check-governance` 与真实源码/文档双向校验；**弃用策略**：≥2 minor 窗口（同 major +2；跨 major 最早 `X.2.0`），矩阵 `docs/DEPRECATIONS.md` 3 项（DEP-001/002/003）含替代路径与迁移提示；**CVE 流程**：根 `SECURITY.md`（支持版本/私有 advisory 入口/分级时限/协调披露/GHSA-CVE/安全港）+ `docs/GOVERNANCE.md`；**安全审计**：`docs/security/AUDIT-2026-12.md` 内部自查报告归档（关闭 3 项已修复缺陷，外审未执行并如实标注）；CI 门禁接入 `check-governance` | 冻结清单 + 弃用矩阵；审计报告归档；`zig build check-governance` 改错即红；治理/安全文档与 CI 门禁全绿 |

## v0.12.x（移动端补齐 + 可复用库）

| 版本 | 状态 | 主题 | 内容 | 验收 |
|---|---|---|---|---|
| **0.12.0** | ✅ 已落地（iOS run 50808789893 / Android run 50808789983） | 移动端 SQL | 新登记 `.sql` 到 iOS / Android 清单（两端对等 26→27，`must_not_have` 移除 `.sql`）；移动端 `window.zilt.sql`（open / exec / query / close + 事务 + 参数绑定；iOS 系统 SQLite / Android `SQLiteDatabase` 或 NDK SQLite）；ACL 范围与桌面一致，越权 → `ScopeUnavailable`/`SqlDenied`；矩阵 / §2.7 / README / ZILT 计数同步 | 模拟器 / emulator CI 断言打开 / 建表 / 查询 / 事务 / 越权拒绝；`check-docs` + 移动端双向防漂移契约通过 |
| **0.12.1** | ✅ 已落地（iOS run 50815059499 / Android run 50815059688） | 移动端 WebSocket | 新登记 `.websocket`（两端 27→28）；复用 `ws.zig` 帧协议 + 平台网络栈（iOS `NSURLSessionWebSocketTask` / Android OkHttp WebSocket）或平台 TCP 上的统一帧层；`wss` 证书 / 明文策略与 `http` 对齐（ATS / `CleartextNotAllowed`）；连接 / 消息 / 关闭码 / 错误事件 | 模拟器 / emulator CI 回环 echo 断言收发 / 关闭 / 错误；帧与握手单测 |
| **0.12.2** | ✅ 已落地（Android run 50822157421 绿；iOS run 51351150073 success，`dialog ok=true` 等 5 项 grep 全过；dismiss 收尾竞态已用有界 NSRunLoop 排空修复） | 移动端消息对话框 | 新增异步 `window.zilt.mobile.dialog.message / confirm / ask`（返回 Promise；iOS `UIAlertController`、Android `AlertDialog`，主线程派发；**不桥接同步 `dialog_fn`** 以避免主线程死锁）；按钮 / 取消 / 默认值 / 输入校验；`interface.zig` 不登记 `.dialog`（保持桌面同步语义，不反向下沉） | 模拟器 / emulator CI 断言 message / confirm / ask 结果与取消路径；决策映射单测 |
| **0.12.3** | ✅ 已落地（Android run 51083432727 / iOS run 51345814793 与整体全绿 run 51351150073 均通过 `nativeCtx ok=true legacyOk=true` CI grep） | 原生插件窗口上下文 | iOS C ABI / Android JNI 注册表扩展：命令回调携带调用方 `UIViewController` / `Activity`（含 window_id / context），宿主按调用 webview 路由；旧 ABI / 旧签名保留兼容 shim；插件可在正确上下文弹 UI / 取材；文档 §6.4 / §6.9 同步 | 模拟器 / emulator CI 断言上下文非空且 window_id 匹配、UI 线程派发；旧签名单测 |
| **0.12.4** | ✅ 已落地（CI run 51341479842 success / Android run 51336664460 success / macOS run 51336664486 success） | 可复用库 I：Zig 包 + 插件 SDK | 共享层（`http_shared` / `ws_std` / `sqlite_ffi` / 插件协议与宿主代理）抽为独立 Zig 包（`packages/` + `build.zig.zon`），外部 Zig 工程可直接依赖；官方 TS 插件 SDK（类型化 `zilt/fs|http|settings` 反向 RPC 客户端、manifest 生成 / 校验、`zilt-plugin.test.json` 运行器）；Zig 插件 SDK（MCP stdio 行协议 + 宿主事件框架）；`zilt plugin new --ts|--zig` 模板 | 独立示例工程仅依赖 Zig 包编译 + 单测通过；TS / Zig SDK 模板 mock-host 测试通过；`npm pack` 产物校验进 CI |
| **0.12.5** | ✅ 已落地并全平台 CI 绿（CI run 51345814716 / Android run 51345814877 / macOS run 51345814881 success；iOS run 51351150073 success 且 `sql ok=true` grep 通过） | 可复用库 II：SQL 驱动抽象 | `sql.zig` 统一驱动接口（连接 / 参数绑定 / 事务 / 结果集）；SQLite 内置，新增可复用 MySQL / PostgreSQL 驱动包（动态加载或纯协议；驱动缺失明确报错，不静默降级）；桌面三端 + 移动两端共享同一契约；`sql` 参数新增可选 `engine`（缺省 sqlite，向后兼容） | SQLite 全量单测 + 移动 CI 回归；MySQL / PostgreSQL 协议 / 连接失败路径单测 + 可选环境 e2e（不阻塞 CI）；文档与能力边界同步 |

## v0.13.x（插件生态 + Agent 驱动 + 体验收口 + 外审）

| 版本 | 状态 | 主题 | 内容 | 验收 |
|---|---|---|---|---|
| **0.13.0** | ✅ 已落地并全量验证（提交 `0bd2091`；CI run 51351149813、macOS run 51351149868、iOS run 51351150073 均 success；Windows / Linux GTK4 新 E2E 步骤均绿） | 插件生态 I：多源 registry 与发布链 | 多索引（`ZILT_PLUGIN_REGISTRIES`，优先级 / 去重 / 回退）；版本约束解析（semver 范围 + `min_zilt` 硬门槛）；索引验签链（ed25519，公钥轮换）；`plugin publish` 产出索引条目 + CI 自动生成 / 验签 / 防回滚；`plugins.lock.json` 记录来源与摘要 | 多源 / 验签 / 回滚 / 版本约束单测；临时 registry 端到端 add / update / search / verify；篡改索引或条目被拒 |
| **0.13.1** | ✅ 已落地（首轮 `51590310455` Windows 暴露 CRLF 漂移并根因修复；复跑 `51595623371` 与最终 CI `51598925897` 均 success） | 插件生态 II：官方插件精选集 | 在原有 4 个官方参考插件外补齐 6 个（总计 10 个）：`markdown` / `crypto` / `cron`（零权限纯计算）、`archive` / `upload`（`zilt/fs` + `zilt/http` 宿主代理）、`diff`（零权限 LCS）；全部最小权限 + 宿主代理 + `zilt-plugin.test.json` + mock-host 测试；新增 `scripts/gen-official-index.mjs` 统一生成 `plugins/official/INDEX.json`、权限清单与 10 份 README，并以 `--check` 确定性校验（注：动态 OS keyring / process-manager 需扩展冻结反向 RPC 面，本版本不擅自越界，留待 major 变更） | 每个插件带 `zilt-plugin.test.json` 与 mock-host 测试；源码守卫（禁直连 fetch / http / fs / child_process）；官方插件索引确定性校验 |
| **0.13.2** | ✅ 已落地（CI `51595623371` / `51598925897` success，Windows + Linux GTK4 `Agent MCP lifecycle E2E` 绿） | Agent 驱动 I：项目生命周期工具面 | `zilt mcp agent`（挂在冻结顶层 `mcp` 下，不新增顶层命令）：`project.templates` / `new` / `build` / `run` / `doctor`、`ui.add_page` / `add_component`、`commands.metadata`、`logs`、`shot` 共 10 个工具；统一 `{ok,tool,data,error}` schema、工程根边界 `ZILT_AGENT_ROOT`、默认只读 ACL `ZILT_AGENT_TOOLS` 与 JSONL 审计；模板占位符渲染与排除覆盖 | `scripts/test-agent-mcp.mjs` 单测 + MCP stdio 端到端（initialize → templates → new → 页面/组件 → build → doctor → shot dry_run → 5 类越界/拒绝 → 审计），已接入 Windows / Linux GTK4 CI |
| **0.13.3** | ✅ 已落地（CI `51595623371` / `51598925897` success，Windows + Linux GTK4 `Agent MCP virtual input E2E` 绿） | Agent 驱动 II：虚拟输入与闭环验证 | `input.*` 10 个工具（connect / mouseMove / mouseClick / mouseDrag / keyboardType / keyboardKey / scroll / waitFor / assert / sequence）；Windows 经自实现最小 RFC6455 CDP 客户端走 `Input.*` / `Input.insertText` / `Runtime.evaluate` / `Page.captureScreenshot`；默认关闭开关 `ZILT_AGENT_VIRTUAL_INPUT=1` + 显式工具授权；调用审计 JSONL；非 Windows 明确 `NotImplemented` | `scripts/test-agent-input.mjs` 本地 mock CDP WebSocket 闭环 E2E（真实帧解析、操作→截图→断言、PNG 魔数、审计、开关/平台门控），已接入 Windows / Linux GTK4 CI |
| **0.13.4** | ✅ 已落地（CI `51598316798` / `51598925897` success；iOS `51598316832` / Android `51598316796` / macOS `51598316792` success） | 体验收口 | 热重载状态保留：`frontend/dev_state.js`（dev 惰性激活，`zig build dev` 注入 `ZILT_DEV_STATE=1` + `?zilt_dev=1`）恢复 tab / 滚动 / 焦点 / 输入草稿，纯逻辑契约 `src/tools/dev_state.zig`；菜单 / 托盘对齐 Tauri 2.13：新增 `zilt:<name>` 8 个原生/模板图标集（`src/zilt/menu_icons.zig`、Windows `LoadIconW` 实装、macOS/Linux 元数据编译对齐）、`menu.show_menu` 别名与 `menu.set` 图标/模板图标运行时更新 | `dev_state` 4 项 Zig 单测 + `scripts/test-dev-state.mjs` DOM 桩 E2E；`menu_icons` / `menu_model` / `builtin` 单测 + `zig build test` 无新增失败；已接入 Windows / Linux GTK4 CI |
| **0.13.5** | ✅ 已落地（最终 CI `51598925897` success，Windows + Linux GTK4 `Pre-audit security evidence check` 绿） | 外审准备（R-7 前置） | 新增 `docs/security/THREAT_MODEL_0.13.md`（8 条信任边界 B1–B8、14 项威胁 T-01–T-14、3 项预审整改）与 `docs/security/EVIDENCE_PACK_0.13.md`（范围、产物签名校验清单、能力/官方插件/Agent 权限矩阵、依赖与 SBOM、残余风险）；`scripts/check-security-evidence.mjs` 确定性门禁；预审整改关闭嵌套 `input.sequence`、Windows CRLF 漂移与 PowerShell 静默吞错 | 威胁表 / 残余风险与实现对齐；预审问题清零；证据包归档；CI `Pre-audit security evidence check (v0.13.5)` 绿 |
| **0.13.6** | 🟢 审计执行与整改闭环完成（维护者 + AI 辅助按运行手册执行，**非第三方认证外审**；报告 `docs/security/AUDIT-2026-12-26.md`，11 项发现全部修复带回归）；独立第三方外审仍未委托（R-7 如实保留，不伪称已审） | 独立外部安全审计（R-7，收尾） | 按 `AUDIT_RUNBOOK_0.13.md` 执行深度审计并整改（B1–B8 全范围）；报告归档 `docs/security/AUDIT-2026-12-26.md`；高危项修复 + 回归作为 1.0 发布门禁；第三方外部机构审计未委托，保留 R-7 弹性标记与发布披露 | 审计执行与整改闭环完成（11 项发现；无开放 Critical/High）；`audit-selfcheck --full` 全绿；全平台 CI 绿；发布说明披露审计性质与范围 |

## v1.0.x（1.0 后平台一致性、发布链与安全硬化）

> 来源：`COMPARISON_TAURI2_WAILS3.md` 剩余差距中的 P1/P2；**不纳入**：真机验证（V-1，当前无真机）、第三方独立外审（R-7，外部委托）、社区/生态运营。
> 每切片沿用「接口先定 → 两端对等 → CI 断言 → 清单/文档同步」；补登平台能力必须同步 `interface.zig` 平台清单、文档计数与 `zig build check-docs` / `check-governance` / `check-plugin-api`。1.0.1 线不破坏 1.0.0 冻结面。

| 版本 | 状态 | 主题 | 内容 | 验收 |
|---|---|---|---|---|
| **1.0.1-a** | ✅ 已落地并验证（本地 25/25；远端 CI `52128141507` / macOS `52128141490` success；tag CI `52526182495` 产出 `SHA256SUMS.txt` + `release-manifest.json` 并发布，本地下载 `verify` OK） | 发布链 I：发布产物清单与校验 | 新增 `scripts/release-assets.mjs`：按平台目录收集 Windows/Linux x64/arm64/macOS 资产、规范命名、生成 `SHA256SUMS.txt` + `release-manifest.json`（版本/commit/大小/sha256/签名与公证状态），`verify` 校验防篡改；CI Windows 与 Linux GTK4 接入单测；tag `release` 作业聚合 Windows + Linux x64/arm64 artifacts，运行 stage/verify 并把资产与清单一起发布；补 secret-gated 签名工具构建步骤 | `scripts/test-release-assets.mjs` 25 项断言全过（清单/哈希/篡改/重复名/缺失平台/未知平台/非法版本或 commit/空资产/符号链接/`--require-signed`）；CI 主流程绿；tag 发布作业生成可复验的 `SHA256SUMS.txt` + `release-manifest.json` |
| **1.0.1-b** | ✅ 已落地（本地 `test-release-signing.mjs` 23/23、远端 CI `52277251938`/`52291438299` success；tag CI `52526182495` 的 `macos-release` 构建 Universal DMG + MAS pkg 成功、`release` 聚合发布成功；secrets 未配置，manifest/Release 如实标记 `unsigned`/`not_configured`） | 发布链 II：签名/公证与 macOS 发行接入 | tag 流水线新增 `macos-release`（`macos-15-intel`，脚本显式交叉构建 arm64+x86_64 双 slice 后 lipo）构建 Universal DMG + MAS pkg，secret-gated 导入 Developer ID 证书（`ZILT_MACOS_IDENTITY`）+ `notarytool` 公证（`APPLE_ID`/`APPLE_APP_PASSWORD`/`APPLE_TEAM_ID`）与 MAS identity；`linux-test` 新增 secret-gated `sign-release-packages.sh`（GPG 签 x64 deb/rpm 并校验）；`release` 作业聚合 macOS 产物，`scripts/release-signing.mjs` 按 secrets 存在性解析状态并写入 manifest/Release 说明，`--require-signed` 严格门禁（`workflow_dispatch require_signed` 或 `vars.ZILT_REQUIRE_SIGNED=true`）；配置说明见 [`RELEASE_PIPELINE.md`](RELEASE_PIPELINE.md) | `scripts/test-release-signing.mjs` 23 项断言全过（三平台全量/缺失/半配置 secrets、flag 输出、摘要、`--require-signed` 与 release-assets 联动）；macOS/Linux 工作流构建成功；签名状态在 manifest 与 Release 说明一致（无凭据时如实 `unsigned/not_configured`） |
| **1.0.1-c** | ✅ 已落地（本地 `pack_formats` 36/36、macOS 交叉编译通过；远端 macOS `52279726025`、主 CI `52279725882`/`52304105206`（含 Linux Packaging 步骤）success） | 桌面文件关联（macOS / Linux） | 扩展 `pack_formats`（`parseFileExts` / `fileAssociationMime` / `normalizeFileExt`、`PackMeta.schemes/file_exts`）：macOS `Info.plist` 写 `CFBundleDocumentTypes`（`CFBundleTypeExtensions` + 自定义 UTI `<app_id>.<ext>`）与 `UTExportedTypeDeclarations`，后端 `ZiltAppDelegate` 实现 `application:openFiles:` → `openFiles` 事件 `{files:[…]}`；Linux deb/AppDir/rpm `.desktop` 写 `MimeType=`（scheme + `application/x-<ext>`）与 `Exec=... %U`，deb `postinst` 逐扩展名 `xdg-mime default`；Windows NSIS `ZILT_INSTALLER_EXT` 支持多扩展名；打包期由 `ZILT_INSTALLER_SCHEME`（默认 `zilt`，Linux 兼容 `ZILT_DEB_SCHEME`）与 `ZILT_INSTALLER_EXT` 注入；运行时 Linux/Windows 已把文件参数放进 `deepLink {url, files}` | macOS/Linux 打包元数据断言（`pack_formats` 3 项单测 + macOS 交叉编译）；macOS `openFiles` 事件接线；`check-docs`/`check-governance` 通过 |
| **1.0.1-d** | ✅ 已落地（本地单测 + macOS 交叉编译/测试编译通过；macOS `52279726025`/`52291438215`、主 CI `52279725882`/`52304105206` success） | macOS 平台一致性 I：autostart / 窗口行为 / fs_watch | macOS 实现并登记 `autostart`（LaunchAgent plist：`autostart.zig` + `system_fn .autostart`）、`window_key_bindings`（`ZiltWindow` 子类 `keyDown:`/`performKeyEquivalent:` + `keybinding.zig`）、`resize_dragging`（主线程鼠标跟踪 + `window_geometry.zig`）、`prevent_overflow`（`visibleFrame` 夹取）、`hide_on_focus_lost`（`orderOut:`）；`fs_watch` 同批 diff 按 inode 配对 `renamed_old/renamed_new`；macOS 能力清单 41→46（ZILT/README/API_FREEZE/interface 同步） | 单测：`keybinding` 2 项、`window_geometry` 2 项、`pack_formats` 36/36、`zig build test` 664/667（仅既有 AppContainer 失败）；macOS 交叉编译 + 11 个测试二进制编译通过；macOS CI 冒烟断言 |
| **1.0.1-e** | 🟡 大部分落地（`per_window_proxy` macOS 因 WebKit Swift-overlay API 边界**不登记**；其余含 `tray_attach_window`/`window_mask`/`data_partition`/`child_webview`/iOS profile 已实装；macOS CI `52291438215` success（`runProfileProbe` 断言全过）、CI `52291438299` success、iOS `52285182752`/`52287773041` success、Android `52284069031` success） | macOS 平台一致性 II 与 WebView profile | macOS：`tray_attach_window`（NSStatusItem 左键 toggle/右键菜单）、`window_mask`（CALayer alpha mask 渲染裁剪）、`data_partition`（`dataStoreForIdentifier:` + `clearStorage({partition})` 删除）、`child_webview`（webviews.* 全 op，eval/reparent/UA/list，cdp NotSupported）；`window.create({proxy})` 仅做独立存储隔离，内存代理不生效（WebKit `proxyConfigurations` 仅 Swift overlay 暴露、无 ObjC 配置类 → `.per_window_proxy` 不登记，边界文档化）；共享 `src/zilt/webview_profile.zig`（partition 清洗/确定性 UUID/代理解析 + 单测）；`window.create({partition})` 字段；iOS `window.create({partition,incognito})` → WKWebsiteDataStore + `clearStorage({partition})` 删除；**Android 无每窗存储/无痕 API，不登记并文档化**；能力清单 macOS 46→50（随后 1.0.1-i 再 +1→51）、iOS 28→30（ZILT/README/API_FREEZE/`check-docs` 同步；移动端对等校验支持平台独占项并强制 README 如实写明两端数字） | `webview_profile` 单测 3/3；macOS 冒烟新增 `tray attach`/`data partition`/`profile clear`/`child webview`/`window mask` 断言（`runProfileProbe`）；`zig build test` 无新增失败；`check-docs`/`check-governance` 通过；macOS/iOS CI 回归（真机暂缓） |
| **1.0.1-f** | 🟡 部分落地（macOS 已实现，macOS CI `52280958493`/`52291438215`、CI `52280958609` success；iOS/Android 策略钩子未接，边界已文档化） | `window.open` 新窗口策略扩展（macOS / 移动端） | macOS `ZiltUIDelegate` 实现 `createWebViewWithConfiguration:forNavigationAction:windowFeatures:`：按 `config.webview.new_window` 四态处理并发送 `webview.new_window`（`deny`/`external`→NSWorkspace/`new_window`→自建 Zilt 窗口/`hook`→挂起 + `newWindowDecision` 回传，缺省 fail-closed）；iOS/Android 本轮保持平台默认行为并登记边界 | macOS 交叉编译（`zig build -Dtarget=aarch64-macos`）通过；macOS CI 冒烟；iOS/Android 未接策略钩子保持未勾（见 `ACCEPTANCE_v1.0.1.md`） |
| **1.0.1-g** | ✅ 已落地（本地单测通过，仅既有 AppContainer 失败；CI `52291438299`/`52304105206` success，Windows/Linux GTK4 `Plugin v2 checks` 与单测全过） | 插件宿主 IPC 强制隔离 | 复核并固化反向 RPC 白名单（`zilt/fs` / `zilt/http` / `zilt/settings` / `zilt/cancel`，其它 `zilt/*` → `MethodNotFound`）、manifest scope 逐项强制（fs `ScopeDenied` / http `Blocked`）、settings schema 限定与事件 `subscribes`/`provides.events` 白名单；新增拒绝审计（`proxyErrorMessage` 提取错误消息 → 插件日志 `proxy <kind> denied: <msg>` / `reverse RPC denied: <msg>`） | 单测：`v1.0.1-g` 拒绝审计消息提取（ScopeDenied/Blocked/MethodNotFound + 成功不触发）；既有 `plugin-registry-e2e` / `plugin-v2-e2e` 回归；Windows/Linux CI 绿 |
| **1.0.1-h** | ✅ 已落地（`zig build` / macOS 交叉编译 / agent-mcp 单测通过；CI `52291438299`/`52304105206` 与 macOS `52291438215` 构建/冒烟全绿；Linux/macOS `zilt shot` 独立 CLI 冒烟未在 CI 单跑，边界已注明） | 跨平台自动化：`zilt shot` macOS/Linux + Agent 非 Windows 输入 | `zilt shot`：Windows CDP 既有路径外，macOS 新增有界 `shotLoop`（页面就绪 + settle → `capturePngBytes` 落盘），Linux 新增 `maybeArmShot` + `SnapshotTask.shot`（WebKitGTK 快照与 GTK4 X11 回退均写文件并退出），CLI 移除 Windows-only 限制并共享同一 `ZILT_SHOT_*` 环境契约/settle/timeout/PNG 校验；Agent MCP `shot` 取消 Windows-only 限制；`input.*` 保持显式 `NotImplemented` 边界（Windows CDP `Input.*`），平台矩阵写入 ZILT §4.12/§4.14 | `zig build`、macOS 交叉编译、`agent-mcp` 测试全过；Linux 后端 ast-check；CI Windows/Linux/macOS 构建与截图冒烟 |
| **1.0.1-i** | ✅ 已落地并验证（本地 `binary_frame` 3/3、`zig build test` 672/675（仅既有 AppContainer 失败）；CI `52291438299`/`52285182663` success、iOS `52285182752` success、macOS `52291438215` success 含 `binOk:true`；`.app` 束差分与运行期自动重启边界已文档化） | 跨平台二进制 IPC 与 macOS 更新器补齐 | 新增 `src/zilt/binary_frame.zig`（ZBF1 帧：seq/total/chunk_len+fnv1a32 逐帧校验，32 KiB/帧）；runtime 注入 `__ziltBinaryFrame`（累积校验后发射既有 `__zilt.sharedBuffer`；旧 `__ziltSharedBufferArrived` 保留回退）；macOS `postBinaryEntry` + 主线程 `drain` 帧化发送（冒烟 `binOk`）、Linux `binaryPostIdle` 切帧化；能力清单 macOS/Linux 登记 `binary_ipc`（非零拷贝边界文档化）；macOS 更新器裸二进制差分（`tryPatchUpdateMacos`，`.app` 束因整束签名仍全量 staging）+ `auto_restart` / 重启接力 helper（`restartHelperTarget` / `runRestartHelperMacos` / `rollbackStagedMacos`） | `binary_frame` 3 项单测；macOS 交叉编译 + `mobile-ios-lib`；CI macOS 冒烟 `binOk` 与 Windows/Linux 单测；文档/能力边界同步 |
| **1.0.1-j** | ✅ 已发布（tag `v1.0.1` → `67f160d`；tag CI `52526182495` success；[Release v1.0.1](https://github.com/WindChenhy/zilt/releases/tag/v1.0.1) 10 附件，`verify` 复验通过；未签名状态如实披露；Linux arm64 产物因 QEMU SKIP 未随附；真机验证/第三方外审按决策不纳入） | 1.0.1 收口、文档与发布 | 全量门禁与本机/CI 证据回填；`COMPARISON_TAURI2_WAILS3.md` 关闭行更新；`RELEASE_NOTES_1.0.1.md` / `ACCEPTANCE_v1.0.1.md` 完成；打 tag `v1.0.1` 并由发布流水线产出带清单/校验和的 Release | 全量本地门禁 + 全平台 CI 绿；Release 资产清单/校验可复验；文档状态一致 |
| 外部/不纳入 | — | 真机验证 / 第三方外审 / 社区生态 | 真机验证（V-1，无真机条件，按用户确认暂缓）；第三方独立安全审计（R-7，外部委托）；Tauri v3 / Wails GPU UI 观察；社区/多语言/插件市场 | 不纳入 1.0.1 实施与验收 |


## 依赖关系

```
0.10.13（文档自动校验）
   └─> 0.11.0 / 0.11.1（新能力必须有清单+文档同步门禁）

0.11.3（强制隔离）
   └─> 0.11.4（多 webview 细粒度，隔离先于扩展面）

0.11.6（1.0 治理）  ← 0.11.0 ~ 0.11.5 全部落地（已完成；1.0.0 发布准备 2026-12-26 完成）

0.12.0 / 0.12.1 / 0.12.2 / 0.12.3（移动端剩余能力，模拟器/emulator CI 验证）
   └─> 0.12.4（Zig 包 + 插件 SDK）
          └─> 0.12.5（SQL 驱动抽象，衔接 0.12.0）

0.12.4（插件 SDK）
   └─> 0.13.0（多源 registry）─> 0.13.1（官方插件精选集）

0.12.3（原生插件上下文）+ 0.13.0 / 0.13.1（插件分工）
   └─> 0.13.2（Agent 生命周期工具面）─> 0.13.3（虚拟输入闭环）

0.12.x ~ 0.13.4 全部新面
   └─> 0.13.5（外审准备）─> 0.13.6（审计执行与整改；第三方独立外审未委托）
          └─> 1.0.0 发布（2026-12-27：tag v1.0.0 + GitHub Release，Windows x64 未签名 setup.exe/zip 附件）
                 └─> 1.0.1-a 发布清单/校验 ─> 1.0.1-b 签名/公证接入 ─> 1.0.1-j 收口发布
                        ├─ 1.0.1-c 文件关联（macOS/Linux）
                        ├─ 1.0.1-d macOS 一致性 I ─> 1.0.1-e macOS 一致性 II / profile
                        ├─ 1.0.1-f window.open 策略扩展
                        ├─ 1.0.1-g 插件宿主 IPC 强制隔离
                        ├─ 1.0.1-h 跨平台自动化（zilt shot / Agent input）
                        └─ 1.0.1-i 跨平台二进制 IPC / macOS 更新器补齐
```

## 暂不排期（按约定忽略）

- **真机行为验收（V-1）**：1.0.1 中实现的 macOS/Linux 平台能力与自动化以 CI（macOS runner / Linux Xvfb / 模拟器）与编译对齐为验证边界；真机行为验收（远程推送真机、真机输入/菜单/托盘/更新器/文件关联等）暂缓，当前无真机条件。
- **第三方独立安全审计（R-7）**：需预算与外部机构委托，保持开放披露，不纳入 1.0.1 实施。
- **生态 / 社区运营**：多语言文档、论坛 / 社区、公共插件市场运营、商业支持（`0.13.0/0.13.1` 只做技术基座，
  不做社区运营）。
- **1.0 发布动作**：`1.0.0` 已于 2026-12-27 发布（tag `v1.0.0` + GitHub Release，Windows x64 未签名 `setup.exe`/`zip` 附件；签名/公证的 macOS/Linux 安装包未随附件分发，见 `docs/RELEASE_1.0_CHECKLIST.md` §4）。
- 其余"不做"沿用 `ZILT.md` §2.10。

## 不做（沿用 `ZILT.md` §2.10）

- 移动端 headless / MCP / server / 桌面式进程外插件 / **应用内更新**
- server TLS（外层反代承担）
- H19 WebExtensions（仅 WebView2 实验探针）
- GTK3 legacy 立即移除（保留至少一个发行版周期）

## 与差距清单的映射

| 差距（`COMPARISON_TAURI2_WAILS3.md`） | 版本 |
|---|---|
| 移动端缺条码 | 0.11.0a（已落地） |
| 移动端缺 NFC | 0.11.0b（已落地） |
| 移动端缺远程推送 | 0.11.1 |
| 移动端无真机 dev 回路 | 0.11.2（已落地） |
| 无强制隔离（Isolation Pattern） | 0.11.3 |
| 多 webview 细粒度控制缺失 | 0.11.4 |
| 无命令元数据内省 / 可视化检查器 | 0.11.5（已落地：运行时内省 + Windows `zilt shot` + 元素检查器） |
| 1.0 治理未开始 | 0.11.6（已落地：冻结清单 + 弃用矩阵 + SECURITY/CVE 流程 + 内部自查报告归档；独立外审 R-7 弹性项待定） |
| iOS 私有桥接初始化器（上架风险） | 0.10.11 |
| 文档与清单漂移 | 0.10.10 / 0.10.13 |
| Android 预测性返回 | 0.11.5（已落地） |
| 移动端缺 SQL（`interface.zig` 未登记 `.sql`） | 0.12.0 |
| 移动端缺 WebSocket（未登记 `.websocket`） | 0.12.1 |
| 移动端缺消息 / 确认对话框 | 0.12.2 |
| 原生插件缺窗口上下文（`UIViewController` / `Activity`） | 0.12.3 |
| 可复用库缺失（需自写 C/Zig 绑定或走进程外插件） | 0.12.4（Zig 包 + 插件 SDK）/ 0.12.5（SQL 驱动抽象） |
| SQL 引擎广度（MySQL / PostgreSQL） | 0.12.5 |
| 插件生态数量级差距（官方插件少、无公共市场） | 0.13.0（多源 registry）/ 0.13.1（官方插件精选集） |
| Agent 驱动缺失（无建项目 / 加页面 / 截图 / 虚拟输入闭环） | 0.13.2 / 0.13.3 |
| 热重载不保留页面状态；菜单 / 托盘缺 2.13 原生图标集 | 0.13.4 |
| 独立外部安全审计（R-7 弹性项）：深度审计执行与整改完成（非第三方）；第三方独立外审未委托/未执行 | 0.13.5（准备）/ 0.13.6（审计执行完成，第三方外审保留披露） |
| 发布签名 / 公证与多平台发行清单 | 1.0.1-a（清单/校验）/ 1.0.1-b（签名/公证接入） |
| macOS / Linux 桌面文件关联 | 1.0.1-c |
| macOS 平台一致性 I（autostart / 窗口行为 / fs_watch rename） | 1.0.1-d |
| macOS 平台一致性 II 与 WebView profile（tray attach / mask / child webview / data_partition；proxy 为 WebKit API 边界） | 1.0.1-e（🟡 大部分落地；CI `52291438215` 已验） |
| `window.open` 新窗口策略 macOS / 移动端 | 1.0.1-f |
| 插件宿主 IPC 强制隔离 | 1.0.1-g |
| `zilt shot` / Agent 虚拟输入跨平台（macOS / Linux） | 1.0.1-h |
| 跨平台二进制 IPC / macOS 更新器差分与 `auto_restart` | 1.0.1-i（✅ 已落地并验证） |
| 1.0.1 收口与发布 | 1.0.1-j |
| 真机验证（V-1）/ 第三方独立外审（R-7）/ 社区生态 | 不纳入 1.0.1（当前无真机 / 外部委托 / 非工程差距） |
