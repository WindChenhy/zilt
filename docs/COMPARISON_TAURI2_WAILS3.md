# Zilt vs Tauri 2 / Wails 3：差距登记

> 状态：2026-12-14 复核（静态代码取证 + 对方官方 release / 插件表核对；未重跑全量测试）；
> 2026-12-21 将剩余差距排入 v0.12.x ~ v0.13.x（见 [`ROADMAP.md`](ROADMAP.md)）：忽略需真机验证项与社区搭建，独立外审留到最后（0.13.6）；
> 2026-12-27 1.0.0 已发布，剩余差距排入 v1.0.1 切片（见 ROADMAP `1.0.1-a` ~ `1.0.1-j`；真机验证与第三方外审不纳入，见 §10）；修正 0.12.3 原生插件窗口上下文状态（已落地）。
> 用途：把「Zilt 还差什么」写成可追溯的清单，每条都对应 [`ROADMAP.md`](ROADMAP.md) 的版本切片。
> 纪律：只记**可验证的差异**；不写「更好/更快」这类无法证伪的结论；对方版本的变更以官方 release 为准。

## 0. 对照基准

| 项目 | 对照版本 | 说明 |
|---|---|---|
| Tauri | **2.13.1**（2026-12-12 稳定线；2.13.0 于 2026-11-28） | 2.13.1 仅 bugfix；v3 仍为 alpha（CLI 3.0.0-alpha.7，运行时解耦 wry / 可选 CEF、Linux 迁 GTK4），未列入对照 |
| Wails | **v3.1.0**（2026-11-01 稳定线） | v3.0.0 于 2026-10-26 发布；v3.2.0 目前仅 nightly，不列入对照；移动端官方标注「实验性」，不在稳定承诺内 |
| Zilt | **v1.0.0（2026-12-27 已发布）** | 0.11.6 治理已落地；0.12.x 移动端 SQL / WebSocket / dialog / 原生插件上下文 / Zig 包与 SQL 驱动已闭环；**0.13.0–0.13.5 已落地**（多源 registry 与发布链、10 个官方插件精选集、Agent 生命周期 MCP 与虚拟输入闭环、热重载状态保留 + 菜单/托盘模板图标、外审威胁表与证据包）；**0.13.6 完成深度审计执行与整改（11 项修复，非第三方认证）**；`build.zig.zon` 已 bump **1.0.0**；独立第三方认证外审仍未委托（R-7 如实披露）；`interface.zig` **77 项**能力枚举，平台清单 63 / 54 / 41 / 28 / 28；Windows x64 未签名 `setup.exe`/`zip` 随 GitHub Release 分发；测试数与门禁以 README / CI 为准 |

---

## 1. 结论摘要

| 类别 | 判定 |
|---|---|
| 桌面核心面（窗口 / IPC / 资产 / ACL / 打包 / 更新） | **基本对齐**；更新器在 Windows / Linux 领先，macOS 已对齐健康确认、`auto_restart` 与裸二进制差分（`.app` 束因整束签名仍全量 staging，1.0.1-i）；SQL 驱动广度在 0.12.5 本地补齐（网络驱动明文 TCP 边界已文档化） |
| 移动端 | **功能性基本对齐**：条码 / NFC（0.11.0a/b）、真机回路（0.11.2）、远程推送 API（0.11.1，待真机验证）、SQL（0.12.0）、WebSocket（0.12.1）已落地；0.12.2 异步消息对话框已实现（CI 待跑）；剩余原生插件窗口上下文等局部缺口 |
| 安全 | **模型齐、强制力弱**：Isolation Pattern 已实装（opt-in，仅 invoke 密封）；插件沙箱强制（Windows AppContainer 0.11.3 / Linux bwrap / macOS sandbox-exec；平台无沙箱时 auto 仍降级 cooperative），能力级 IPC 隔离仍弱于 Tauri 的 capability-scoped IPC；Tauri 官方 `persisted-scope` 已覆盖 fs/asset 落盘，Zilt `acl.json` kind 范围更广但不再独有 |
| 开发体验 | **部分对齐**：运行时命令内省 + 元素检查器（`window.zilt.inspector`）已实装；`zilt shot` CLI 截图三桌面端实装（Windows CDP；macOS/Linux 1.0.1-h，真机验证暂缓）；Agent MCP 生命周期/虚拟输入工具面已落地（虚拟输入仅 Windows） |
| 生态与治理 | **治理机制已补（0.11.6）**：API 冻结清单 + 弃用矩阵（≥2 minor）+ CVE/安全策略 + 内部自查报告；语言生态规模、插件市场、社区与独立外审仍为结构性/弹性差距 |

---

## 2. 桌面面逐项

| 维度 | Zilt | Tauri 2.13 | Wails 3.1 | 判定 | 版本 |
|---|---|---|---|---|---|
| 窗口 / 多窗口 | 多窗口 + 子 webview + 形状 mask + per-window UA | 多窗口成熟；multiwebview 仍 unstable（`add_child` / `reparent`） | v3 重做应用/窗口生命周期，多窗口一等公民 | 持平（Zilt 在 mask / child 上更全，Tauri 在 mulitwebview 更深） | — |
| `window.open` 策略 | v0.11.4：四态 `webview.new_window`（deny / external / new_window / hook；Windows + Linux）；1.0.1-f：macOS 经 `WKUIDelegate` 补齐同一四态与 hook 回传（缺省 fail-closed）；子 webview per-webview UA/加速键/`reparent`（三桌面端；macOS 1.0.1-e）、子 CDP（Win；Linux/macOS `NotSupported`）；iOS/Android 未接策略钩子（保持平台默认） | `WindowConfig::on_new_window`、`browser_accelerator_keys` | 未对标 | **三桌面端对齐；移动端未接（小幅落后）** | 1.0.1-f |
| 菜单 / 托盘 | 菜单 + 托盘 + 托盘挂窗；0.13.4 增 `zilt:<name>` 8 个原生/模板图标集、`menu.show_menu` 与运行时 `menu.set` 图标更新 | 2.13 增 per-item handler、native/template icon、`show_menu` | 菜单 + 托盘 | 已对齐（Windows 原生/模板图标实装；macOS/Linux 编译对齐，真机暂缓） | 0.13.4 |
| WebView 面 | eval / devtools / downloads / screenshot / find-in-page 三端；**CDP 仅 Windows**（子 webview CDP 仅 Windows；macOS/Linux 子 CDP `NotSupported`）；数据分区 / 子 webview 三桌面端（macOS 1.0.1-e）；窗口级 profile 隔离与删除 macOS / iOS（`WKWebsiteDataStore`，1.0.1-e）；Android 无每窗存储/无痕 API、macOS 无每窗代理（WebKit `proxyConfigurations` 仅 Swift overlay 暴露，无 ObjC 入口；`window.create({proxy})` 仅独立存储隔离）——边界均已文档化 | 同类，CEF 可选（v3）；2.13 增 macOS/iOS/Windows profile 隔离与删除 | 同类 | **基本对齐（Android 无每窗 profile API 边界已文档化）** | 1.0.1-e |
| 资产服务 | 自定义 scheme / AssetLoader，无本地 HTTP | 自定义协议 + `tauri://localhost` | 同类 | 持平 | — |
| IPC | 事件 + 流 + 二进制（Windows：WebView2 SharedBuffer 零拷贝；**macOS/Linux：ZBF1 帧化 evaluate 通道（1.0.1-i，非零拷贝、逐帧 fnv1a32、旧 base64 回退保留）**；移动端仅事件） | 事件 + channel（2.12 修过跨 webview 越权；raw IPC 全平台） | 事件 + bindings（`[]byte` base64） | **基本对齐（WebKit 平台非零拷贝边界已文档化）** | 1.0.1-i |
| Linux 栈 | **GTK4 + WebKitGTK 6.0** 默认（`-Dgtk=gtk3` 为 legacy；`build.zig` 默认 gtk4） | GTK3 / webkit2gtk-4.1（v3 才迁 GTK4） | GTK4 默认，v3.1 移除 GTK3 | **领先 Tauri 2，与 Wails 持平** | — |
| 打包 | NSIS/MSI/MSIX、deb/rpm/AppImage/AUR/Flatpak、DMG/公证/MAS、APK/AAB | 同类齐全 | 同类 + Wake 打包签名工具 + MSIX 指南 | 持平 | — |
| 文件关联 | **三桌面端**（1.0.1-c）：Windows NSIS `file_exts` + 运行时 `deep_link.file_ext`；macOS `Info.plist` `CFBundleDocumentTypes` + 自定义 UTI + `application:openFiles:` → `openFiles`；Linux `.desktop` `MimeType=` + `Exec=… %U` + deb `xdg-mime default`；移动模板已自带（iOS `CFBundleDocumentTypes` / Android `intent-filter`） | `bundle.fileAssociations`（Win/macOS） | `fileAssociations`（config.yml + app options） | **已对齐（编译/元数据断言 + CI；真机验证暂缓）** | 1.0.1-c |
| 更新器 | ed25519 + **差分补丁 + 健康确认/回滚（Windows / Linux）**；macOS：全量 staging + 健康确认清理 + **裸二进制差分 + `auto_restart` / 重启接力（1.0.1-i）**；`.app` 束因整束签名仍全量 staging（边界文档化） | 官方全量包 + minisign；delta 靠社区插件（pre-release） | 可插拔 provider + 加密验证 + 原子替换 | **领先（Windows / Linux）；macOS 基本对齐（`.app` 束差分边界文档化）** | 1.0.1-i |
| 无头 / 服务器 | headless（3 桌面）+ server 会话；TLS 交反代 | 无官方 server 形态 | **server build 为正式特性** | 持平（TLS 策略不同） | — |
| 命令内省 | 编译期 TS codegen + WML；**运行时 `window.zilt.commands.metadata()` + `window.zilt.inspector` + `zilt shot`（Windows）已实装（0.11.5）** | 2.13 增 `command_metadata!` 运行时内省 | 静态分析生成 bindings | **已对齐（Windows 验证；shot 其他平台暂缓）** | 已关闭（0.11.5） |
| SQL / 数据库 | SQLite（桌面三端动态加载 sqlite3；**移动端已落地（0.12.0：iOS 系统 SQLite / Android SQLiteDatabase）**；引擎广度已在 0.12.5 本地补齐） | `sql` 插件：sqlx 支持 SQLite / MySQL / PostgreSQL，五端 | Go 任意 `database/sql` 驱动直接编入 | **基本对齐（0.12.5 本地补齐纯 Zig MySQL/PG 线协议驱动与可选 `engine` 参数；网络驱动 v1 明文 TCP 边界已文档化，CI 待回填）** | 0.12.0 / 0.12.5 |

---

## 3. 安全

| 维度 | Zilt | Tauri 2.13 | Wails 3.1 | 判定 | 版本 |
|---|---|---|---|---|---|
| 权限模型 | capability ACL（deny → capability → scope），运行时 grant/revoke 落盘 `acl.json`（kind 覆盖 fs / shell / http / sql 等） | capability 文件（permission + scope），远程域 IPC 收口；官方 `persisted-scope` 插件持久化 fs/asset scope 变更（五端） | 无同等细粒度模型 | 模型相当；**运行时授权落盘范围更宽，但不再是 Zilt 独有** | — |
| 强制隔离 | **已实装** isolation 模式（opt-in）：随机 origin 隔离 iframe + HMAC-SHA256 签名 + 512 槽 nonce 防重放，明文 invoke 拒绝（`src/zilt/isolation.zig`）；仅密封 invoke，事件不密封；插件宿主 IPC 代理仍是协作式边界（OS 沙箱见下行） | **Isolation Pattern**（危险 API 放独立上下文） | 无 | **机制相当**（均为 opt-in）；差异在插件宿主未隔离 | 插件面 0.11.3 |
| 插件沙箱 | `off` / `auto` / `strict` 三档；Linux `bwrap`、macOS `sandbox-exec`、**Windows AppContainer（0.11.3）**；strict 不可用则拒绝装载（`src/zilt/plugin_sandbox.zig`）；Job Object 仍施加资源限制 | IPC 隔离 + capability 约束 | 无插件体系（Go 包直接编入） | **基本对齐**：三平台 OS 沙箱均落地；平台沙箱不可用时 `auto` 仍降级 `cooperative`，能力级 IPC 隔离弱于 Tauri | Windows AppContainer 已落地（0.11.3）；强制默认待评估 |
| 供应链 | registry v2 + lock + verify（树哈希 / 清单哈希 + ed25519 registry 验签） | 无内置（靠 crates/npm 生态） | 无内置 | **领先** | — |
| 安全流程 | `SECURITY.md`：GitHub 私有 advisory → 分级响应时限 → 协调披露 → GHSA/CVE 申请 + 安全港；内部自查（`AUDIT-2026-12.md`）+ 0.13.x 深度审计与整改（`AUDIT-2026-12-26.md`，11 项修复，非第三方）；**独立第三方外审未委托（R-7 如实披露）** | 安全公告 + GHSA 流程 | 跟随 Go 安全流程 | **机制对齐；第三方独立外审仍为可选弹性项** | 0.13.6 审计执行完成 |

---

## 4. 移动端

| 维度 | Zilt | Tauri 2.13 | Wails 3.1 | 判定 | 版本 |
|---|---|---|---|---|---|
| 平台就绪度 | iOS 15+ / Android 8+，**26 项两端对等**；返回键按历史动态启停（`OnBackPressedCallback` 仅 `canGoBack` 时启用；manifest `enableOnBackInvokedCallback=true`，首屏交系统动画） | 移动端稳定线，2.13 按历史状态启用返回回调，首屏交系统播放 Android 16 预测性返回动画 | **实验性**（不在稳定承诺） | 介于两者之间；**预测性返回已对齐（0.11.5）** | 已关闭（0.11.5） |
| 多窗口 | Android 多 Activity；**iOS UIScene（iPad 可开第二 scene）** | 无移动多窗口 | 无 | **领先** | — |
| 系统能力 | share / haptics / picker / geolocation / biometrics（含设备密码回退）/ notification / clipboard / deeplink / sysinfo；**barcode（0.11.0a）/ nfc（0.11.0b）/ push（0.11.1）已落地** | 官方插件集另有 upload / stronghold 等；biometric 设备凭据 Zilt v0.10.9 已对齐 | 依赖 Go 包，移动面薄 | **基本对齐**（条码 / NFC / 推送已关闭；stronghold / upload 由加密 `store` 与 `http`（含上传进度）部分覆盖） | 已关闭（0.11.0a/b / 0.11.1） |
| 数据与实时（SQL / WebSocket） | 移动端 SQL（0.12.0）与 WebSocket（0.12.1：iOS NSURLSessionWebSocketTask / Android OkHttp，回环 echo CI 验证）均已落地；`http` 五端可用 | `sql`（SQLite/MySQL/PostgreSQL）与 `websocket` 插件五端可用 | 实验性，靠 Go 包 | **基本对齐（移动端 SQL / WS 已落地；0.12.5 本地补 MySQL/PG 纯协议驱动，CI 待回填）** | 0.12.0 / 0.12.1 / 0.12.5 |
| 消息对话框 | 同步 `dialog` 仍不桥接（同步模态与异步 picker 会死锁）；0.12.2 新增**异步** `window.zilt.mobile.dialog.message / confirm / ask`（Promise + `mobileDialog` 事件；iOS `UIAlertController` / Android `AlertDialog`；不登记 `.dialog`） | `dialog` 插件五端支持文件 + message / ask / confirm | 实验性 | **基本对齐（异步面已补；同步面有意不下沉）** | 0.12.2（已实现，CI 待跑） |
| 原生插件窗口上下文 | **已实装（0.12.3）**：iOS C ABI `InvokeContext` 携带 `window_id` / `is_main_thread` / `view_controller`，Android 携带 `activity`/`webview`，旧 ABI 保留兼容 shim；CI 断言 `[ios]/[android] nativeCtx ok=true legacyOk=true` | 2.13 `run_mobile_plugin_with_webview`：按调用 webview 传 controller/activity，支持上下文 UI | — | **已关闭（0.12.3）** | 0.12.3 |
| 远程推送 | `window.zilt.mobile.push.register({foreground})`：APNs / FCM token + 权限状态 + 前台展示策略（0.11.1；真机待验证） | 需第三方/自接 APNs-FCM（亦无官方推送插件） | 同左 | **领先（可选）**：两家均无官方内置推送 | 已落地（0.11.1） |
| 真机开发 | `zilt mobile run`（0.11.2）：构建 → 设备发现 → 安装 → 启动 → 日志流；`--dev-url` 热重载，`--dry-run` 可测 | `tauri android dev` 直连真机（含权限申请、日志） | 实验性 | 基本对齐（iOS 真机安装仍需外部签名） | 已关闭（0.11.2） |
| 真机自动化 | 无（WebDriver 限桌面） | 移动端亦无官方 WebDriver | 无 | 持平 | 观察 |
| 应用内更新 | 明确不做 | 移动端不支持（桌面才支持） | 移动端不支持 | 持平 | — |
| iOS 场景激活 | 模板 `ZiltScene.swift`（0.10.11）优先走公开 `UISceneSessionActivationRequest`；仅构建环境缺 `swiftc` 时回落 `_initWithSession:role:`（CI 默认走 Swift shim） | — | — | **已对齐**（缺 swiftc 的低环境仍回落私有） | 已关闭（0.10.11） |

---

## 5. 开发体验

| 维度 | Zilt | Tauri 2.13 | Wails 3.1 | 判定 | 版本 |
|---|---|---|---|---|---|
| 热重载 | `zig build dev`（Vite HMR / 反代）；**0.13.4 重建后保留 tab / 滚动 / 焦点 / 输入草稿**（`dev_state.js`，dev 惰性激活） | `tauri dev` | `wails3 dev`（重建后保留 tab / 滚动 / 光标） | **已对齐（Windows DOM 桩 E2E；其他平台编译对齐）** | 0.13.4 |
| 原生 GPU UI | 无（WebView 单栈） | 无（v3 alpha 解耦 runtime，仍是 WebView / CEF） | **preview**：Go 写 UI、GPU 原生绘制，含 64 类组件 / 布局 / 动效工具链 | 观察（对方未稳定） | — |
| 元素检查器 | `window.zilt.inspector`：页内点选高亮 + 布局 / 源码位置 / 无障碍告警（shadow DOM 隔离；0.11.5，Windows 冒烟 `c-inspect`） | DevTools / inspector | **点选元素看布局与源码位置 + 无障碍告警** | **基本对齐（Windows 验证；其他平台真机验证暂缓）** | 已关闭（0.11.5） |
| 命令行截图 | `zilt shot [app] [-o out.png]`（Windows CDP / macOS AppKit / Linux WebKitGTK + X11 回退；统一 `ZILT_SHOT_*` 契约 + PNG 校验；1.0.1-h） | 无 | **`wails3 shot`** | **基本对齐（三桌面端实装；真机验证暂缓）** | 1.0.1-h |
| Agent 驱动 | `zilt mcp agent`（冻结 `mcp` 下）：项目生命周期 10 工具 + 虚拟输入 10 工具（根边界/工具级 ACL/默认关闭开关/CDP 闭环）；0.13.2 / 0.13.3 已落地（mock CDP 闭环 E2E + Windows 冒烟/CI） | 无官方 | **agent 可建项目 / 加组件 / 截图 / 虚拟输入** | **已对齐（开发侧工具面；真机 UI 输入需 Windows 实机运行）** | 0.13.2 / 0.13.3 |
| 模板数量 | 12 套前端模板 + 移动壳工程 | `create-tauri-app` + 插件 add | 少量模板 | 持平 | — |
| 绑定生成 | TS codegen + WML | invoke + 社区 tauri-specta | 静态分析（注释/参数名直通） | 持平 | — |
| 工具链稳定性 | **Zig 0.17.x 语言仍在演进**，升级破坏性 | Rust 稳定 | Go 稳定 | **落后（风险）** | 长期 |

---

## 6. 生态与治理（非代码差距）

| 项 | Zilt | Tauri | Wails | 说明 |
|---|---|---|---|---|
| 插件生态 | **30 个官方插件**（10 个 Node 进程外插件 + 20 个纯 Zig 原生二进制插件，含 `vault`、`s3`、`excel`、`compress` 等；最小权限/宿主代理/源码守卫/确定性索引与五端平台支持表；registry v2 支持按平台预编译 targets 分发）+ 参考实现 | 30+ 官方插件 + 社区 | Go 包直接编入二进制 | 官方插件数量级差距关闭；社区市场/生态运营仍不做 |
| 插件分发 | 自建 registry v2 | crates.io + npm | Go modules | 无公共市场；0.13.0 已支持多源 registry 与验签轮换（无社区市场运营） |
| 可复用库 | 需自写 C/Zig 绑定或走进程外插件（已提供 6 个独立 Zig 包 `http_shared`/`ws_std`/`sqlite_ffi`/`plugin-kit`/`mysql_driver`/`postgres_driver` 与官方 TS/Zig 插件 SDK） | 任意 crate | 任意 Go 包 | **语言选择的固有代价**（Zig 包 + 插件 SDK + SQL 驱动抽象已本地落地；不消除生态规模差） |
| 社区 / 文档 | 中文单语，solo 维护 | 多语言文档 + 大量教程 + 商业支持 | 中等社区 + 双周 minor / nightly 构建 | 采用门槛差距；不排期（按要求忽略社区搭建） |
| 版本治理 | **1.0.0 已发布（2026-12-27）**：API 冻结清单（`docs/API_FREEZE.md` + `check-governance` 双向校验）、弃用矩阵（≥2 minor，`docs/DEPRECATIONS.md`）、CVE/安全策略、内部自查 + 0.13.x 深度审计整改；独立第三方外审未委托（R-7 如实披露） | 1.x → 2.x 迁移路径 + 3.0 alpha 迁移指南 + 安全公告 | v2 → v3 迁移指南；v2 已进入维护期 | **治理机制与 1.0 版本就绪；第三方外审/生态/社区仍落后** | 1.0.0 已发布（2026-12-27） |

---

## 7. Zilt 领先项（可验证）

| 能力 | 依据 |
|---|---|
| 差分更新 + 健康确认/回滚 + auto_restart（Windows / Linux；macOS 1.0.1-i 对齐裸二进制差分与 auto_restart，`.app` 束因整束签名仍全量 staging） | `updater` 能力 + Windows WM_TIMER / Linux g_timeout / macOS 10s 健康线程 + 重启接力 helper；Tauri 官方为全量包，Wails 无 delta |
| Linux GTK4 默认 | `build.zig` 默认 `-Dgtk=gtk4`（gtk4 + webkitgtk-6.0）；Tauri 2 仍 GTK3 |
| 移动端多窗口 | Android 多 Activity + iOS UIScene；两家均无 |
| 事件按 window_id 路由 | iPhone 单 scene 门禁 + iPad 第二窗口 `leaked=0` 断言（`.github/workflows/mobile.yml`） |
| MCP 工具级 ACL | `mcp` 能力 + 工具白名单（`ZILT_MCP_TOOLS`） |
| WebView2 四供应模式 | `bundler.zig` download / embed / offline / skip |
| 供应链校验 | registry v2 + lock + verify |
| 窗口形状 mask / 子 webview（三桌面端） | `window_mask` / `child_webview`（macOS 1.0.1-e 补齐；mask 为 CALayer alpha 渲染裁剪，命中区仍为矩形） |
| 远程推送（APNs / FCM + 前台展示策略，0.11.1） | `push` 能力 + iOS APNs / Android `ZiltMessagingService`；Tauri / Wails 均无官方内置推送 |

---

## 8. 维护约定

1. 每次对方发 **minor**（Tauri 2.x、Wails 3.x），跑一次本表复核：只改「判定」与「版本」两列。
2. 新增差距必须同时给出：对方依据（release note / 文档链接）、Zilt 现状（能力枚举或代码位置）、落地版本。
3. 差距关闭后不删行，标 `已关闭（版本）`，保留可追溯性。
4. 与 [`ROADMAP.md`](ROADMAP.md) 的映射表同步更新。

## 9. 参考来源

- Tauri 2.13 发布说明：<https://v2.tauri.app/blog/tauri-2.13>
- Tauri 2.13.0 changelog：<https://v2.tauri.app/release/tauri/v2.13.0>
- Tauri 2.12.0（IPC channel 跨 webview 越权修复）：<https://tauri.app/release/tauri/v2.12.0>
- Tauri v3 alpha 说明：<https://dev.to/ahmadazimi/tauri-v3-alpha-explained-decoupled-webview-runtimes-wry-vs-cef-and-the-v2-migration-guide-51dj>
- Wails v3.0.0 发布公告：<https://wails.io/zh-cn/blog/wails-v3-released>
- Wails v3.1.0 changelog（无 CGO 后端 / YAML 构建 / 便携打包）：<https://wails.io/changelog/>
- Wails 文件关联：<https://v3.wails.io/guides/file-associations/>
- Wails 路线图 / 状态：<https://v3.wails.io/status/>
- Wails 2026-12 月报（GPU 工具包 / shot / MCP）：<https://v3.wails.io/blog/monthly-update-december-2026>
- Tauri 官方插件目录（barcode / NFC / biometric / upload / stronghold）：<https://tauri.app/plugin/>
- Tauri delta 更新插件（社区，pre-release）：<https://github.com/orgs/tauri-apps/discussions/16154>
- Tauri 2.13.1 changelog（仅 bugfix）：<https://v2.tauri.app/release/tauri/v2.13.1/>
- Tauri 插件目录与 persisted-scope：<https://v2.tauri.app/plugin/>、<https://v2.tauri.app/plugin/persisted-scope/>
- Tauri sql / websocket / dialog 插件（五端平台表）：<https://github.com/tauri-apps/plugins-workspace/tree/v2/plugins/sql>、<https://github.com/tauri-apps/plugins-workspace/tree/v2/plugins/websocket>、<https://github.com/tauri-apps/plugins-workspace/tree/v2/plugins/dialog>
- Tauri stronghold / upload 插件（五端平台表）：<https://github.com/tauri-apps/plugins-workspace/tree/v2/plugins/stronghold>、<https://github.com/tauri-apps/plugins-workspace/tree/v2/plugins/upload>
- Wails 最新稳定 release（v3.1.0；v3.2.0 仅 nightly）：<https://github.com/wailsapp/wails/releases>
- Wails v3.1 发布公告：<https://wails.io/blog/wails-v3-1-released/>

## 10. v1.0.1 规划映射（2026-12-27）

按维护者决策：真机验证（V-1，当前无真机）与第三方独立外审（R-7，外部委托）不纳入 1.0.1；社区/生态类差距不列入工程切片。

| 剩余差距 | 1.0.1 切片 | 验收边界 |
|---|---|---|
| 发布产物清单 / 校验和 / 签名状态可验证 | 1.0.1-a（已实施）/ 1.0.1-b（已实施，CI 已验证） | 脚本单测 + CI 主流程 + tag 发布作业；无凭据时如实标记 unsigned |
| 桌面文件关联仅 Windows | 1.0.1-c（已实施，编译/元数据断言） | 打包元数据断言 + 文件打开事件（macOS/Linux CI，无真机） |
| macOS 缺 autostart / 窗口按键与行为 / fs_watch rename | 1.0.1-d（已实施，macOS CI 冒烟成功） | macOS CI 单测/冒烟 + 能力清单同步 |
| macOS 缺 tray attach / mask / child webview；macOS/iOS 缺 profile 隔离（macOS 每窗代理受 WebKit Swift-overlay API 边界不登记） | 1.0.1-e（✅ 大部分落地；per_window_proxy macOS 边界；CI `52291438215` 已验） | macOS CI + iOS 模拟器 CI |
| `window.open` 策略仅 Windows/Linux | 1.0.1-f（macOS 已实施，CI 成功；移动端未接） | macOS CI + iOS/Android 模拟器 CI |
| 插件宿主 IPC 强制隔离深度 | 1.0.1-g（已实施，CI 成功） | 负向拒绝测试 + Linux/Windows 插件 E2E |
| `zilt shot` / Agent 虚拟输入仅 Windows | 1.0.1-h（已实施，CI 成功；虚拟输入仍 Windows） | 单测 + Linux Xvfb / macOS runner 冒烟 |
| 跨平台二进制 IPC；macOS 更新器差分 / auto_restart | 1.0.1-i（✅ 已落地并验证，CI `52291438215`/`52291438299`） | 协议/更新器单测 + CI（真机验收暂缓；`.app` 束差分边界文档化） |
| 1.0.1 收口与发布 | 1.0.1-j（已实施） | 全量门禁 + 全平台 CI + Release 清单可复验 |
| 真机验证（V-1）/ 第三方独立外审（R-7）/ 社区生态 | 不纳入 | 如实披露，不伪称已完成 |
