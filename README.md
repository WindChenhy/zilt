# Zilt

[![CI](https://img.shields.io/github/actions/workflow/status/WindChenhy/zilt/ci.yml?label=ci&logo=github)](https://github.com/WindChenhy/zilt/actions/workflows/ci.yml)
[![macOS](https://img.shields.io/github/actions/workflow/status/WindChenhy/zilt/macos.yml?label=macos&logo=apple)](https://github.com/WindChenhy/zilt/actions/workflows/macos.yml)
[![Android](https://img.shields.io/github/actions/workflow/status/WindChenhy/zilt/android.yml?label=android&logo=android)](https://github.com/WindChenhy/zilt/actions/workflows/android.yml)
[![iOS](https://img.shields.io/github/actions/workflow/status/WindChenhy/zilt/mobile.yml?label=ios&logo=apple)](https://github.com/WindChenhy/zilt/actions/workflows/mobile.yml)
[![version](https://img.shields.io/badge/version-v1.0.1-blue)](https://github.com/WindChenhy/zilt/releases)
[![license](https://img.shields.io/badge/license-MIT-green)](LICENSE)
[![zig](https://img.shields.io/badge/zig-0.17.1-orange)](https://ziglang.org)

基于系统 WebView 的跨平台 GUI 框架，框架本体用 **Zig** 实现。前端写 HTML/CSS/JS（或任意框架），
后端是编译成单个二进制的 Zig。

## 简介

Zilt 把「前端跑在系统 WebView 里、后端用 Zig 写」做成开箱可用的一整套：窗口与 WebView、
IPC 与事件、资产服务、capability ACL、插件宿主、打包分发、更新器、移动端壳工程。
对标 Tauri 2 / Wails v3，区别在后端语言（Zig，无 GC、单二进制）与插件模型（进程外协议而非同语言扩展）。

五个平台共用**同一份前端运行时**（`ipc.runtime_js`）与**同一套能力授权语义**，各端只替换传输层与
原生能力实现：

| 端 | 上行 | 下行 | 资产 origin |
|---|---|---|---|
| Windows | WebView2 `postMessage` | `ExecuteScript` | `https://zilt.app` |
| Linux | WebKitGTK script message | `evaluate_javascript` | `zilt://app` |
| macOS / iOS | `WKScriptMessageHandler` | `evaluateJavaScript` | `zilt://app` |
| Android | `WebMessageListener` → JNI | `evaluateJavascript` | `https://zilt.app` |

不内嵌浏览器引擎，也不起本地 HTTP 服务器——资产经自定义 scheme 或 `WebViewAssetLoader` 直接服务。

## 快速开始

前置：**Zig 0.17.1+**。

- **Windows** 10/11：系统自带 WebView2，无需额外 SDK
- **Linux**：GTK4 + WebKitGTK 6.0 开发包（`libgtk-4-dev libwebkitgtk-6.0-dev`）；GTK3 legacy 为
  `-Dgtk=gtk3` + `libgtk-3-dev libwebkit2gtk-4.1-dev`
- **macOS**：Xcode Command Line Tools（`xcode-select --install`）
- **iOS**：macOS + 完整 Xcode（静态库 `zig build mobile-ios-lib` 可在任意平台做编译检查）
- **Android**：JDK 17+、Android SDK、NDK r27

新建项目（12 套模板：vue / react / svelte / solid / preact / angular / vanilla / htmx + TS 变体；`create-zilt-app` npm 包尚未发布到 registry，先在仓库根目录构建 CLI 再生成）：

```sh
zig build                                    # 生成 zig-out/bin/zilt
./zig-out/bin/zilt new ../my-app -t solid    # 模板名见 zilt new --list
cd ../my-app && zig build run                # Vite 系模板先 cd frontend && npm install && cd .. && zig build frontend
```

新手学习路线：[学习路径与核心概念](https://windchenhy.github.io/zilt/guide/learning-path) · [实战教程：第一个完整应用](https://windchenhy.github.io/zilt/guide/first-app) · [常见问题与故障排查](https://windchenhy.github.io/zilt/guide/faq) · [API 速查与配置手册](https://windchenhy.github.io/zilt/guide/api-cheatsheet)

在本仓库开发示例应用：

```sh
zig build gen     # 生成 TS 绑定与能力清单
zig build run     # 启动示例应用（embedded 资产）
zig build dev     # dev 模式（磁盘服务 / Vite HMR / 反代）
zig build test    # 单元测试（当前 657/660 通过，2 项 skip；CI 全平台通过）
zig build doctor  # 环境自检：Zig / WebView / 打包工具链 / 图标 / 前端产物
zilt shot zig-out/bin/zilt-app.exe -o shot.png   # CLI 截图（v0.11.5，Windows 实装）
```

移动端真机 / 模拟器开发回路（v0.11.2）：

```sh
zilt mobile init --platform android -d . -n "My App"
zilt mobile run -p android --dev-url http://127.0.0.1:5173   # adb reverse + 安装 + 启动 + 日志流
zilt mobile run -p ios --dev-url http://$(scutil --get LocalHostName).local:5173
zilt mobile run -p android --dry-run   # 只打印命令（CI / 排查用）
```

> 热重载交给前端 dev server（Vite 等）：壳工程只把 dev URL 交给 WebView。
> Android 仅 debug 变体放开明文 HTTP；iOS 只开 `NSAllowsLocalNetworking`（`.local` 主机名）。

## 特性

- **五平台一套代码**：Windows / Linux / macOS / iOS / Android，全部使用系统 WebView
- **无本地 HTTP 服务**：`zilt://app` 自定义 scheme 或 `WebViewAssetLoader`，资产直接来自二进制
- **Capability ACL**：来源信任 → deny 名单 → capability → scope 逐层判定；运行时 grant/revoke 落盘 `acl.json`
- **受限文件访问**：scope 根 + 相对路径，`..` / 绝对路径 / 盘符 / UNC / ADS / NUL 全部拒绝（watch 与流式读限 Windows / Linux）
- **加密 store**：Windows DPAPI / Linux libsecret / macOS·iOS Keychain / Android Keystore，前端语义一致
- **移动端文件与身份**：`mobile.pick` / `save` / `pickFolder` 统一异步 picker；剪贴板 `text`/`html`/`files`；
  生物识别默认仅生物特征，可按需回退设备密码/图案
- **多 WebView 细粒度（v0.11.4，Windows / Linux）**：`webview.new_window` 四态 + `onNewWindow` 策略钩子（缺省/5s 超时 fail-closed deny）；子 webview per-webview UA / 浏览器加速键（Linux 仅记录对齐）、`reparent`、独立 CDP（`webviewsCdp`，Linux NotSupported）
- **命令内省与检查器（v0.11.5）**：`window.zilt.commands.metadata()`（与 codegen 同源）；`window.zilt.inspector` 页内点选高亮 + 布局 / 源码位置 / 无障碍告警（runtime JS 全平台注入，Windows 冒烟验证）；`zilt shot` CLI 截图（Windows 实装，CI artifact）
- **HTTP / WebSocket**：`http` 五端可用、`ws` 四端（Windows / Linux / macOS / 后续移动端），同一份契约；
  流式 `httpChunk` 与 `httpUploadProgress` 事件逐字段同形
- **进程外插件**：MCP stdio 行协议，语言无关；`zilt/fs` / `zilt/http` 宿主代理收口，沙箱三档，
  附带 lock / verify / registry v2 供应链校验
- **更新器**：ed25519 清单验签 + 差分补丁 + 健康确认与回滚（Windows / Linux 全量；macOS 裸二进制差分 + `.app` 束全量 staging，auto_restart 三桌面端对齐）
- **一套打包链**：NSIS / MSI / MSIX / zip、deb / rpm / AppImage / AUR / Flatpak、
  `.app` / DMG / 公证 / Universal / MAS、APK / AAB
- **绑定与声明式 API**：TS 绑定 codegen、WML 声明式 HTML 绑定（`data-zilt-event` 等）
- **自动化面**：headless HTTP（仅绑 127.0.0.1）三桌面端可用；server 会话、MCP（工具级 ACL）、
  WebDriver 限 Windows / Linux

### 平台

| 平台 | 最低版本 | WebView 引擎 | 能力项 |
|---|---|---|---|
| Windows | 10 / 11 | WebView2（四供应模式：download / embed / offline / skip） | 63 |
| Linux | GTK4 + WebKitGTK 6.0（Ubuntu 24.04 / Debian 13+） | WebKitGTK；GTK3 legacy 一周期 | 55 |
| macOS | 10.13+（`LSMinimumSystemVersion` 默认值） | WKWebView（另提供 MAS 变体） | 51 |
| iOS / iPadOS | 15.0+ | WKWebView | 30 |
| Android | 8.0+（minSdk 26，targetSdk 35） | Android WebView | 28 |

## 已实现能力

> 能力清单的唯一来源是 `src/zilt/platform/interface.zig`：**77 项 × 5 平台**，两个双向防漂移契约在
> `zig build test` 里强制——已实装必须在清单里（防漏登记），无实现证据不得登记（防虚报）。

| 能力组 | 项数 | Win | Linux | macOS | iOS | Android |
|---|:-:|:-:|:-:|:-:|:-:|:-:|
| 窗口与外观 | 11 | 11/11 | 10/11 | 10/11 | 2/11 | 2/11 |
| WebView / 内容 | 16 | 16/16 | 13/16 | 11/16 | 2/16 | 0/16 |
| IPC / 资产 | 4 | 4/4 | 4/4 | 4/4 | 2/4 | 2/4 |
| 安全 / 数据 | 7 | 7/7 | 7/7 | 7/7 | 6/7 | 6/7 |
| 系统集成 | 17 | 17/17 | 16/17 | 16/17 | 4/17 | 4/17 |
| 运行 / 更新 / 分发 | 8 | 8/8 | 5/8 | 3/8 | 0/8 | 0/8 |
| 移动专属 | 14 | 0/14 | 0/14 | 0/14 | 14/14 | 14/14 |

**桌面共有面**：窗口 / 多窗口 / 窗口状态 / 透明 / 覆盖式标题栏 / 每窗 UA、`devtools`、下载、资产服务、
IPC + 事件、capability ACL、受限 fs、`store`（可加密）、`http`、`sql`、
托盘 / 菜单 / 通知 / 剪贴板 / 拖放 / 对话框、深链 / 单实例（HMAC 密封）/ 全局快捷键 / shell / sysinfo / 主题、
headless / MCP / server、更新器、打包。

**移动端（iOS 30 / Android 28，对等 28 项；iOS 另加 `data_partition` 窗口数据分区（`window.create({partition})` → `WKWebsiteDataStore dataStoreForIdentifier:`，`clearStorage({partition})` 删除持久化存储）与 `incognito` 无痕（`nonPersistentDataStore`）——Android WebView 无每窗存储/无痕 API，故不登记）**：窗口 + **多窗口**（Android 多 Activity；iOS UIScene——iPad 可开第二窗口，iPhone 系统只允许单 scene）、资产服务、IPC / 事件、
capability ACL、受限 fs（仅 app 私有目录）、`store`（Keychain / Keystore）、`http`、`sql`（系统 SQLite）、`websocket`（系统 WebSocket）、通知 / 剪贴板 / 深链 / sysinfo、
`barcode`（无相机/未授权返回错误）/ `nfc`（NDEF 读 + 写；无硬件返回 `NfcUnavailable`）/  `share` / `haptics` / `safe_area` / `orientation` / `mobile_lifecycle` / `picker` / `mobile_plugins` /
`geolocation` / `biometrics` / `native_plugins` / `push`（APNs / FCM；未配置或模拟器返回明确错误码）；
另有不登记 `.dialog` 的异步消息对话框 `mobile.dialog.message / confirm / ask`（返回 Promise；iOS `UIAlertController` / Android `AlertDialog`）。

**相对 Tauri 2 / Wails 3 的不同**（完整差距登记见 [`docs/COMPARISON_TAURI2_WAILS3.md`](docs/COMPARISON_TAURI2_WAILS3.md)，
版本安排见 [`docs/ROADMAP.md`](docs/ROADMAP.md)）：差分更新 + 健康回滚（Windows / Linux）；AppImage 自包含 WebKit；Wayland 全局快捷键双路
（portal + X11）；窗口形状 mask / 子 WebView；MCP（resources / prompts / 工具级 ACL）；Windows `printToPdf`；
WebView2 四供应模式；插件语言无关（进程外 MCP stdio，任意语言实现）。

**边界（如实标注）**：移动端无 headless / MCP / server / 桌面式进程外插件 / 应用内更新；JS 插件宿主可用；
多窗口 Android 走多 Activity、iOS 走 UIScene（**iPhone 同时只显示一个 scene，`create` 返回 `{id:null}`**；
iPad 真多 scene，场景激活经模板自带的 Swift 薄封装走公开 API；构建环境缺 `swiftc` 时才回落到私有桥接初始化器）；同步 `dialog` 在移动端不桥接
（同步模态与异步 picker 会死锁），文件选择/保存/文件夹走 `mobile.pick` / `mobile.save` / `mobile.pickFolder`，消息/确认/输入对话框走异步
`mobile.dialog.message / confirm / ask`（`mobileDialog` 事件，不登记 `.dialog`）；`fs` 仅 app 私有目录；App Links / Universal Links
需站点文件 + 真机验证；三端 `http` 的 `insecure_tls` 与 `upload_resumable` 一律拒绝，iOS 不支持
`follow_redirects:false`，macOS 未强制 `timeout_ms`；macOS 无流式 channel（二进制 IPC 为帧化 evaluate 通道，非零拷贝；Windows 为 SharedBuffer）；macOS 每窗代理未实装（WebKit `proxyConfigurations` 仅 Swift overlay 暴露，无 ObjC 入口 → `window.create({proxy})` 只做独立存储隔离，不登记 `.per_window_proxy`）；
server TLS 由外层反代承担；插件宿主代理是**协作式边界**
（`sandboxMode` 如实上报，不宣称已隔离）；子 webview 在 Windows / Linux / macOS（1.0.1-e：UA·reparent·eval 实装，加速键仅记录，子 CDP `NotSupported`）落地，iOS / Android 未支持；`window.open` 策略 hook 在 Windows / Linux / macOS（1.0.1-f）落地，移动端未接入（真机验证暂缓）。
`zilt shot` CLI 截图在 Windows / macOS / Linux 桌面均已实装（1.0.1-h）；元素检查器为纯运行时 JS（Windows 冒烟验证）；Agent 虚拟输入 `input.*` 仍仅 Windows 实装。

## 写一个命令

```zig
// src/commands.zig —— 每个 pub fn 自动成为前端可 invoke 的命令
pub fn greet(ctx: zilt.Context, args: struct { name: []const u8 }) !struct { message: []const u8 } {
    return .{ .message = try std.fmt.allocPrint(ctx.allocator, "Hello, {s}!", .{args.name}) };
}
```

```js
const g = await window.zilt.invoke('greet', { name: 'Zilt' });   // 或使用生成的 TS 绑定：greet({ name: 'Zilt' })
```

## 插件与示例

- 官方插件精选集（`plugins/official/`，**30 个**官方插件 = 10 个无外部依赖的 Node MCP 插件 + 20 个纯 Zig 原生二进制插件；最小权限 + 宿主代理 + 源码守卫；索引 `plugins/official/INDEX.json`）
  - Node `.mjs`（10）：`github`、`llm`、`rss`、`backup`、`markdown`、`crypto`、`cron`、`archive`、`diff`、`upload`
  - 纯 Zig 原生（20，`zig build` 自动安装到 `zig-out/plugins/official/<name>/bin/`，不依赖 Node）：`vault`、`s3`、`webhook`、`compress`、`excel`、`notes`、`image-info`、`data-convert`、`json-schema`、`template`、`mime`、`datetime`、`semver`、`dotenv`、`text-utils`、`path-tools`、`calculator`、`color`、`uuid`、`validate`
  - 统一清单 / README / 确定性校验：`node scripts/gen-official-index.mjs --check`；mock-host 全命令端到端：`node scripts/test-official-plugins.mjs`
- 插件 SDK（v0.12.4）：TS/Node SDK `@zilt/plugin-sdk`（`packages/plugin-sdk-ts/`，反向 RPC 客户端 + manifest 工具 + `zilt-plugin.test.json` mock-host 运行器）与 Zig `plugin-kit`（`packages/plugin-kit/`）；脚手架 `zilt plugin new --ts|--zig`（默认模板保留）
- 独立 Zig 包（v0.12.4 / v0.12.5，`packages/` 下 `http_shared` / `ws_std` / `sqlite_ffi` / `plugin_kit` / `mysql_driver` / `postgres_driver` 六个包）：外部工程可只依赖包而不依赖桌面壳，消费示例见 `examples/standalone-packages/`；门禁脚本 `node scripts/test-plugin-sdks.mjs`
- 插件 registry 生态（v0.13.0）：`ZILT_PLUGIN_REGISTRIES` 多源优先级/去重/拉取回退（验签失败硬拒绝）、semver 范围约束 + `min_zilt` 硬门槛、ed25519 keyring 多公钥与多签信封公钥轮换、`plugin publish` 自动签名与 `sequence`、`plugin registry verify/sign` 与 `--prev` 防回滚校验、`plugins.lock.json` 记录来源索引摘要与约束；端到端门禁 `node scripts/plugin-registry-e2e.mjs`
- SQL 驱动抽象（v0.12.5）：`window.zilt.sql.query/execute/migrate` 可选第 4 参 `engine`（缺省 `sqlite` 完全不变；`mysql` / `postgresql` 时 `db` 填 DSN），五端共享纯 Zig 线协议 MySQL / PostgreSQL 驱动（连接 / 认证 / 查询失败明确报错，绝不静默回退 SQLite；驱动 v1 为明文 TCP，安全边界见 `docs/ZILT.md` §2.4 / §4.11）
- 参考实现：`plugins/demo`（Zig）、`plugins/pilot-store`（Node，自持状态）
- 应用模板：`templates/` 下 12 套前端模板 + `templates/mobile/` 移动壳工程
- 插件 API 参考（manifest v2 / 反向 RPC / 权限矩阵）由 `zig build gen-plugin-api` 生成，
  `zig build check-plugin-api` 保证它与源码不漂移

## 社区与交流

📖 **官方文档与社区站**：中文 <https://windchenhy.github.io/zilt/> · English <https://windchenhy.github.io/zilt/en/>（共支持 11 种语言，由 `website/` 通过 GitHub Pages 自动发布）

官方社区直接建在 GitHub 上，欢迎参与讨论、提问和展示作品：

- 💬 **[Discussions](https://github.com/WindChenhy/zilt/discussions)**：使用求助去 [Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a)（可标记最佳答案）、新功能想法去 [Ideas](https://github.com/WindChenhy/zilt/discussions/categories/ideas)、作品展示去 [Show and tell](https://github.com/WindChenhy/zilt/discussions/categories/show-and-tell)，版本动态看 [Announcements](https://github.com/WindChenhy/zilt/discussions/categories/announcements)。
- 👋 新同学先看 **[欢迎帖与社区指南](https://github.com/WindChenhy/zilt/discussions/1)**。
- 🐛 已确认的 Bug 与边界清晰的功能任务请提交 [GitHub Issues](https://github.com/WindChenhy/zilt/issues)（请使用对应表单模板）。
- 🔒 安全漏洞请勿公开发帖，请按 [`SECURITY.md`](SECURITY.md) 走 [私有安全公告](https://github.com/WindChenhy/zilt/security/advisories/new)。

## 贡献

详细贡献指南见 [`CONTRIBUTING.md`](CONTRIBUTING.md)。大型功能或 API 变更建议先在 [Discussions Ideas](https://github.com/WindChenhy/zilt/discussions/categories/ideas) 讨论确认方向，然后：

```sh
zig build test                 # 单测：0 失败
zig build check-docs           # README / docs/ZILT.md 能力数字与 interface.zig 一致
zig build check-governance     # 1.0 冻结清单 / 弃用矩阵 / 安全归档门禁
zig build check-plugin-api     # 生成物与源码一致
bash scripts/macos/check.sh --build-only          # 交叉编译检查
zig build mobile-ios-lib && zig build mobile-android-lib
```

CI 覆盖 Windows / Linux（GTK4 + GTK3 legacy + arm64）/ macOS / iOS 模拟器 / Android 模拟器，
移动端与桌面分 workflow，避免互相拖慢。

## 许可证

MIT —— 见 [LICENSE](LICENSE)。

```
Copyright (c) 2026 WindChenhy
```

按 MIT 条款，你可以在保留版权声明与许可声明的前提下自由使用、修改、分发、再许可与商业使用；
软件按「原样」提供，不附带任何担保。

## 状态

当前最新发布为 **v1.0.1**（v1.0.0 于 2026-12-27 发布，v1.0.1 已发布 Universal macOS `.dmg`/`.pkg` 等三桌面平台 Release 附件，详见 [`docs/RELEASE_NOTES_1.0.1.md`](docs/RELEASE_NOTES_1.0.1.md)）：桌面三平台、
iOS / Android 移动端、插件平台 v2、独立 Zig 包（6 个）、多源 registry 与 30 个官方插件精选集（10 Node + 20 纯 Zig 原生）、
Agent 生命周期 MCP 与虚拟输入闭环、热重载状态保留与菜单/托盘模板图标均已交付。

**1.0 治理与发布准备**：
- API 冻结清单（[`docs/API_FREEZE.md`](docs/API_FREEZE.md) + `zig build check-governance`）、弃用矩阵（[`docs/GOVERNANCE.md`](docs/GOVERNANCE.md) / [`docs/DEPRECATIONS.md`](docs/DEPRECATIONS.md)，≥2 minor 窗口）、安全策略与 CVE 流程（[`SECURITY.md`](SECURITY.md)）。
- 安全审计：[`docs/security/AUDIT-2026-12.md`](docs/security/AUDIT-2026-12.md)（0.11.6 内部自查）、[`docs/security/AUDIT-2026-12-26.md`](docs/security/AUDIT-2026-12-26.md)（0.13.x 深度审计执行与整改：11 项发现全部修复带回归）、[`docs/security/THREAT_MODEL_0.13.md`](docs/security/THREAT_MODEL_0.13.md)、[`docs/security/EVIDENCE_PACK_0.13.md`](docs/security/EVIDENCE_PACK_0.13.md)。**独立第三方认证外审未委托、未执行（R-7 如实保留，发布材料不得宣称已通过外部审计）**。
- 1.0 就绪清单与验收：[`docs/RELEASE_1.0_CHECKLIST.md`](docs/RELEASE_1.0_CHECKLIST.md)、[`docs/ACCEPTANCE_v1.0.md`](docs/ACCEPTANCE_v1.0.md)、发布说明 [`docs/RELEASE_NOTES_1.0.0.md`](docs/RELEASE_NOTES_1.0.0.md)；已知边界：macOS / Linux / iOS 真机验证按既定纪律暂缓（模拟器/emulator CI + 编译对齐验证）。
- 暂缓：需真机设备验证的能力验证项；多语言文档仍在规划（社区渠道已开放，见上文「社区与交流」）
