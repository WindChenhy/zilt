# Zilt vs Tauri 2 / Wails 3：差距登记

> 状态：2026-12-13 复核。
> 用途：把「Zilt 还差什么」写成可追溯的清单，每条都对应 [`ROADMAP.md`](ROADMAP.md) 的版本切片。
> 纪律：只记**可验证的差异**；不写「更好/更快」这类无法证伪的结论；对方版本的变更以官方 release 为准。

## 0. 对照基准

| 项目 | 对照版本 | 说明 |
|---|---|---|
| Tauri | **2.13.0**（2026-11-28 稳定线） | v3 仍为 alpha（运行时解耦 wry / CEF、Linux 迁 GTK4），未列入对照 |
| Wails | **v3.1.0**（2026-11-01） | v3.0.0 于 2026-10-26 发布；移动端官方标注「实验性」，不在稳定承诺内 |
| Zilt | **v0.10.9**（本仓库 `main`） | 5 端、74 项能力枚举、`zig build test` 622+/627；0.10.10 为文档收口规划版本，尚未 bump |

---

## 1. 结论摘要

| 类别 | 判定 |
|---|---|
| 桌面核心面（窗口 / IPC / 资产 / ACL / 打包 / 更新） | **基本对齐**，更新器与 Linux 栈领先 |
| 移动端 | **功能性落后**：系统能力（条码 / NFC / 推送）与真机回路缺失 |
| 安全 | **模型齐、强制力弱**：Isolation Pattern 已实装（opt-in，仅 invoke 密封）；插件沙箱在平台可用时强制（bwrap / sandbox-exec / Job Object），Windows 缺 AppContainer，整体仍弱于 Tauri 的 capability-scoped IPC |
| 开发体验 | **落后**：无可视化检查器、无 CLI 截图、无运行时命令内省 |
| 生态与治理 | **结构性落后**：语言生态规模、插件市场、社区、1.0 治理 |

---

## 2. 桌面面逐项

| 维度 | Zilt | Tauri 2.13 | Wails 3.1 | 判定 | 版本 |
|---|---|---|---|---|---|
| 窗口 / 多窗口 | 多窗口 + 子 webview + 形状 mask + per-window UA | 多窗口成熟；multiwebview 仍 unstable（`add_child` / `reparent`） | v3 重做应用/窗口生命周期，多窗口一等公民 | 持平（Zilt 在 mask / child 上更全，Tauri 在 mulitwebview 更深） | — |
| `window.open` 策略 | 静态三态策略 `webview.new_window`（deny / external / new_window）；无 per-request 回调与浏览器快捷键开关 | `WindowConfig::on_new_window`、`browser_accelerator_keys` | 未对标 | **落后（小）** | 0.11.4 |
| 菜单 / 托盘 | 菜单 + 托盘 + 托盘挂窗 | 2.13 增 per-item handler、native/template icon、`show_menu` | 菜单 + 托盘 | 小幅落后（2.13 的原生图标集） | 观察 |
| WebView 面 | eval / devtools / downloads / screenshot / find-in-page 三端；**CDP 仅 Windows**；数据分区 / 子 webview 仅 Windows + Linux，macOS 未登记 | 同类，CEF 可选（v3）；2.13 增 macOS/iOS/Windows profile 隔离与删除 | 同类 | **小幅落后（macOS 面）** | 观察 |
| 资产服务 | 自定义 scheme / AssetLoader，无本地 HTTP | 自定义协议 + `tauri://localhost` | 同类 | 持平 | — |
| IPC | 事件 + 流 + 二进制（WebView2 SharedBuffer；**macOS/Linux 无零拷贝通道，Linux 走 base64 分块**） | 事件 + channel（2.12 修过跨 webview 越权；raw IPC 全平台） | 事件 + bindings（`[]byte` base64） | **小幅落后** | 观察 |
| Linux 栈 | **GTK4 + WebKitGTK 6.0** 默认 | GTK3 / webkit2gtk-4.1（v3 才迁 GTK4） | GTK4 默认，v3.1 移除 GTK3 | **领先 Tauri 2，与 Wails 持平** | — |
| 打包 | NSIS/MSI/MSIX、deb/rpm/AppImage/AUR/Flatpak、DMG/公证/MAS、APK/AAB | 同类齐全 | 同类 + MSIX 指南 | 持平 | — |
| 文件关联 | **仅 Windows（NSIS `file_exts`）**；macOS `Info.plist` 无 `CFBundleDocumentTypes`，Linux `.desktop` 只注册 scheme | `bundle.fileAssociations`（Win/macOS） | `fileAssociations`（config.yml + app options） | **落后（小）** | 未排期 |
| 更新器 | ed25519 + **差分补丁 + 健康确认/回滚** | 官方全量包 + minisign；delta 靠社区插件（pre-release） | 可插拔 provider + 加密验证 + 原子替换 | **领先** | — |
| 无头 / 服务器 | headless（3 桌面）+ server 会话；TLS 交反代 | 无官方 server 形态 | **server build 为正式特性** | 持平（TLS 策略不同） | — |
| 命令内省 | 编译期 TS codegen + WML | 2.13 增 `command_metadata!` 运行时内省 | 静态分析生成 bindings | **落后（小）** | 0.11.5 |

---

## 3. 安全

| 维度 | Zilt | Tauri 2.13 | Wails 3.1 | 判定 | 版本 |
|---|---|---|---|---|---|
| 权限模型 | capability ACL（deny → capability → scope），运行时 grant/revoke 落盘 `acl.json` | capability 文件（permission + scope），远程域 IPC 收口 | 无同等细粒度模型 | 模型相当，**粒度外落盘是 Zilt 独有** | — |
| 强制隔离 | **已实装** isolation 模式（opt-in）：随机 origin 隔离 iframe + HMAC-SHA256 签名 + 512 槽 nonce 防重放，明文 invoke 拒绝（`src/zilt/isolation.zig`）；仅密封 invoke，事件不密封 | **Isolation Pattern**（危险 API 放独立上下文） | 无 | **机制相当**（均为 opt-in）；差异在插件宿主未隔离 | 插件面 0.11.3 |
| 插件沙箱 | `off` / `auto` / `strict` 三档；Linux `bwrap`、macOS `sandbox-exec`、Windows Job Object；strict 不可用则拒绝装载（`src/zilt/plugin_sandbox.zig`）；Windows 无 AppContainer | IPC 隔离 + capability 约束 | 无插件体系（Go 包直接编入） | **部分对齐**：OS 资源隔离有，能力级 IPC 隔离弱于 Tauri | 0.11.3 |
| 供应链 | registry v2 + lock + verify | 无内置（靠 crates/npm 生态） | 无内置 | **领先** | — |
| 安全流程 | 内部自查，无 CVE 流程 / 外审 | 安全公告 + GHSA 流程 | 跟随 Go 安全流程 | **落后（治理）** | 0.11.6 |

---

## 4. 移动端

| 维度 | Zilt | Tauri 2.13 | Wails 3.1 | 判定 | 版本 |
|---|---|---|---|---|---|
| 平台就绪度 | iOS 15+ / Android 8+，22→23 项两端对等；返回键始终拦截（`canGoBack` → `goBack`，否则 `finish`） | 移动端稳定线，2.13 按历史状态启用返回回调，首屏交系统播放 Android 16 预测性返回动画 | **实验性**（不在稳定承诺） | 介于两者之间；**预测性返回落后（小）** | 观察 |
| 多窗口 | Android 多 Activity；**iOS UIScene（iPad 可开第二 scene）** | 无移动多窗口 | 无 | **领先** | — |
| 系统能力 | share / haptics / picker / geolocation / biometrics（含设备密码回退）/ notification / clipboard / deeplink / sysinfo | 官方插件集另有 **barcode / NFC / upload / stronghold** 等；biometric 设备凭据 Zilt v0.10.9 已对齐 | 依赖 Go 包，移动面薄 | **落后（关键）** | 0.11.0 / 0.11.1 |
| 原生插件窗口上下文 | 全局注册表，命令同步返回 JSON；未把调用方 `UIViewController` / `Activity` 传给插件 | 2.13 `run_mobile_plugin_with_webview`：按调用 webview 传 controller/activity，支持上下文 UI | — | **落后（小）** | 未排期 |
| 远程推送 | 仅本地通知 | 需第三方/自接 APNs-FCM（亦无官方推送插件） | 同左 | 持平（都不内置） | 0.11.1（可选领先） |
| 真机开发 | `zilt mobile run`（构建/安装/启动/日志 + `--dev-url` 热重载，`--dry-run` 可测） | `tauri android dev` 直连真机（含权限申请、日志） | 实验性 | 基本对齐（iOS 真机安装仍需外部签名） | — |
| 真机自动化 | 无（WebDriver 限桌面） | 移动端亦无官方 WebDriver | 无 | 持平 | 观察 |
| 应用内更新 | 明确不做 | 移动端不支持（桌面才支持） | 移动端不支持 | 持平 | — |
| iOS 场景激活 | `_initWithSession:role:`（私有桥接） | — | — | **合规风险（Zilt 独有）** | 0.10.11 |

---

## 5. 开发体验

| 维度 | Zilt | Tauri 2.13 | Wails 3.1 | 判定 | 版本 |
|---|---|---|---|---|---|
| 热重载 | `zig build dev`（Vite HMR / 反代）；重建后不保留页面状态 | `tauri dev` | `wails3 dev`（重建后保留 tab / 滚动 / 光标） | **小幅落后** | 观察 |
| 原生 GPU UI | 无（WebView 单栈） | 无（v3 alpha 解耦 runtime，仍是 WebView / CEF） | **preview**：Go 写 UI、GPU 原生绘制，含 64 类组件 / 布局 / 动效工具链 | 观察（对方未稳定） | — |
| 元素检查器 | 无（仅 DevTools） | DevTools / inspector | **点选元素看布局与源码位置 + 无障碍告警** | **落后** | 0.11.5 |
| 命令行截图 | 无 | 无 | **`wails3 shot`** | **落后** | 0.11.5 |
| Agent 驱动 | MCP server 暴露 app 能力（工具级 ACL） | 无官方 | **agent 可建项目 / 加组件 / 截图 / 虚拟输入** | 目标不同，DX 落后 | 观察 |
| 模板数量 | 12 套前端模板 + 移动壳工程 | `create-tauri-app` + 插件 add | 少量模板 | 持平 | — |
| 绑定生成 | TS codegen + WML | invoke + 社区 tauri-specta | 静态分析（注释/参数名直通） | 持平 | — |
| 工具链稳定性 | **Zig 0.17.x 语言仍在演进**，升级破坏性 | Rust 稳定 | Go 稳定 | **落后（风险）** | 长期 |

---

## 6. 生态与治理（非代码差距）

| 项 | Zilt | Tauri | Wails | 说明 |
|---|---|---|---|---|
| 插件生态 | 4 个官方 MCP 插件 + 2 参考实现 | 30+ 官方插件 + 社区 | Go 包直接编入二进制 | 数量级差距 |
| 插件分发 | 自建 registry v2 | crates.io + npm | Go modules | 无公共市场 |
| 可复用库 | 需自写 C/Zig 绑定或走进程外插件 | 任意 crate | 任意 Go 包 | **语言选择的固有代价** |
| 社区 / 文档 | 中文单语，solo 维护 | 多语言文档 + 大量教程 + 商业支持 | 中等社区 + 每周发版 | 采用门槛差距 |
| 版本治理 | 1.0 治理未开始（API 冻结 / 弃用策略 / 外审） | 1.x → 2.x 迁移路径 + 安全公告 | v2 → v3 迁移指南 | **最大非技术差距** |

---

## 7. Zilt 领先项（可验证）

| 能力 | 依据 |
|---|---|
| 差分更新 + 健康确认/回滚 | `updater` 能力；Tauri 官方为全量包，Wails 无 delta |
| Linux GTK4 默认 | `linux_target_capabilities` + CI；Tauri 2 仍 GTK3 |
| 移动端多窗口 | Android 多 Activity + iOS UIScene；两家均无 |
| 事件按 window_id 路由 | iPhone 单 scene 门禁 + iPad 第二窗口 `leaked=0` 断言 |
| MCP 工具级 ACL | `mcp` 能力 + 工具白名单 |
| WebView2 四供应模式 | download / embed / offline / skip |
| 供应链校验 | registry v2 + lock + verify |
| 窗口形状 mask / 子 webview | `window_mask` / `child_webview` |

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
