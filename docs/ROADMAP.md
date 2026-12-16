# Zilt 版本规划（v0.10.x / v0.11.x）

> 本文件承接 2026-12 的对标结论（见 [`COMPARISON_TAURI2_WAILS3.md`](COMPARISON_TAURI2_WAILS3.md)），
> 把 P0–P2 差距落到具体版本切片。
>
> 分支约定：
> - **v0.10.x 只做收口**：缺陷、文档、合规、CI 门禁。**不新增能力枚举**（`interface.zig` 不变或只补登记）。
> - **v0.11.x 是 1.0 前最后一个 minor**：承接能力面扩展，每个切片遵守「接口先定 → 两端对等 → CI 硬断言 →
>   清单与 §2.8 同步」。
> - v0.11.6 完成后进 1.0（API 冻结）。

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

## 依赖关系

```
0.10.13（文档自动校验）
   └─> 0.11.0 / 0.11.1（新能力必须有清单+文档同步门禁）

0.11.3（强制隔离）
   └─> 0.11.4（多 webview 细粒度，隔离先于扩展面）

0.11.6（1.0 治理）  ← 0.11.0 ~ 0.11.5 全部落地
```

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
| 文件关联（桌面 macOS/Linux）、移动原生插件窗口上下文、macOS / 移动端 WebView profile 面、跨平台二进制 IPC | 未排期（0.11.x 收尾前评估） |
| macOS 更新器补齐（差分 / auto_restart；健康确认 0.11.5 已落地） | 未排期（0.11.x 收尾前评估） |
| SQL 引擎广度（MySQL/PostgreSQL）、移动端 SQL / WebSocket、移动端消息对话框 | 未排期（0.11.x 收尾前评估） |
