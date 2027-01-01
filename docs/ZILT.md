# Zilt 手册

> **本文件是 Zilt 的唯一设计/能力/运维文档**（v1.0.0 更新）。
> 合并自原 `ROADMAP.md`、`DESIGN_v0.5-v0.7_roadmap.md`、`DESIGN_v0.6.0_flavors.md`、
> `DESIGN_v0.7_plugins.md`、`DESIGN_v0.7.6_plugin_security.md`、`DESIGN_v0.7.7-v0.8.md`、
> `DESIGN_v0.9-v0.10_mobile.md`、`IMPLEMENTATION_STATUS_v0.8.2-v0.8.4.md`、`MOBILE.md`、
> `MOBILE_DISTRIBUTION.md`、`MACOS_PLAN.md`、`MACOS_MAS.md`、`PLUGINS.md`、
> `SECURITY_CHECKLIST.md`、`THREAT_MODEL.md`、`ADR_v0.5.7_macos_updater.md`、
> `ADR_v0.7_plugin_loading.md`；历史版本的逐切片计划与验收明细不再保留（git 历史与 tag 可查）。
>
> **两份文档单独保留**：
> - [`PLUGIN_API.md`](PLUGIN_API.md)——由 `zig build gen-plugin-api` 生成、`zig build check-plugin-api`
>   校验的精确 API 参考，**不要手改**；
> - [`WML.md`](WML.md)——声明式 HTML 绑定（WML）的语法规格，代码注释直接引用它。
>
> 定位：基于系统 WebView 的跨平台 GUI 框架（对标 Tauri 2 / Wails v3），框架本体用 **Zig** 实现。
> 当前基线：**v1.0.0**（桌面三平台 + iOS/Android 移动端 + 插件平台 v2 + 多源 registry/官方插件精选集 + Agent MCP/虚拟输入 + 6 个独立 Zig 包）。

---

## 1. 架构

### 1.1 是什么 / 不是什么

- **是**：一个把「前端跑在系统 WebView 里、后端用 Zig 写」这件事做得尽量完整的框架——窗口、
  IPC、资产服务、绑定 codegen、安全 ACL、插件宿主、打包分发、更新器、移动端壳工程。
- **不是**：浏览器引擎（用 WebView2 / WKWebView / WebKitGTK / Android WebView）、
  WebView 沙箱实现者（归上游）、服务端框架、跨语言运行时（插件走进程外协议而非 ABI 共享）。

### 1.2 运行时模型

```
┌──────────────────────────── WebView（系统引擎）────────────────────────────┐
│  应用前端（HTML/CSS/JS）  +  ipc.runtime_js（同一份，跨五平台）             │
│      window.zilt.invoke / emit / on / channel / binary                     │
└───────────────▲──────────────────────────────────────┬─────────────────────┘
        上行（JSON/二进制）                     下行（__ziltDeliver）
┌───────────────┴──────────────────────────────────────▼─────────────────────┐
│  Zig dispatch（builtin → 应用命令 → 插件命令）                              │
│   ├─ security.allowed：来源信任 → deny 名单 → capability ACL → scope       │
│   ├─ system_api.Request：fs / http / sql / store / tray / …（各端后端实现） │
│   └─ ipc.events：emit / 窗口路由 / channel credit                           │
└────────────────────────────────────────────────────────────────────────────┘
```

各端只替换「传输层」与「原生能力实现」，`ipc.runtime_js` 与 ACL 语义逐字复用：

| 端 | 上行 | 下行 | 资产 origin |
|---|---|---|---|
| Windows | WebView2 `postMessage` | `ExecuteScript("__ziltDeliver(...)")` | `https://zilt.app`（自定义 scheme handler） |
| Linux | WebKitGTK script message | `evaluate_javascript` | `zilt://app` |
| macOS | `WKScriptMessageHandler("zilt")` | `evaluateJavaScript` | `zilt://app` |
| iOS | `WKScriptMessageHandler("zilt")` | `evaluateJavaScript` | `zilt://app` |
| Android | `WebMessageListener` / `addJavascriptInterface` → `nativePostMessage` | `evaluateJavascript`（UI 线程） | `https://zilt.app`（`WebViewAssetLoader`） |

**Android 的 transport shim**：注入一段 JS 把 `window.webkit.messageHandlers.zilt` 伪装出来，
指向 `window.ziltAndroid`，因此 runtime 不需要新增 transport 分支（模型与 macOS 同形）。

### 1.3 模块地图

```text
src/zilt/
  ipc.zig              IPC 主体：JSON/binary 帧、事件路由、channel credit、runtime_js
  builtin.zig          __zilt.* 内置命令表（window/webview/fs/http/store/sql/dialog/…）
  system_api.zig       system_fn 请求/结果联合体（fs/http/acl/store/… 的唯一契约）
  security.zig         capability ACL、origin 解析、导航策略、header 校验、CSP hash
  fs_api.zig           平台无关 fs 安全核心：isSafeRelative / joinChecked / globMatch
  fs_shared.zig        macOS/iOS/Android 共用的 fs 实现（12 个操作 + scope 根）
  http_shared.zig      平台无关 HTTP：头解析、multipart、三类事件载荷、明文判定
  acl_store.zig        运行时授权表（acl.json）+ 判定委托 security.scopeAllowedWith
  isolation.zig        隔离 iframe 密封（HMAC-SHA256 + nonce 重放缓存）
  plugin_*.zig         插件 manifest / 宿主 / 沙箱 / 设置 / 权限 / lock / registry
  mobile_store.zig     移动端加密 store（Keychain / Keystore）
  updater.zig patch.zig upload_resume.zig   更新链（验签 / 差分 / 断点续传）
  mcp.zig server_session.zig                自动化面（MCP stdio / headless server）
  flavor_merge.zig     RFC 7396 配置合并；config.zig 为运行时配置结构
src/zilt/platform/{windows,linux,macos,ios,android}/  各端后端
src/tools/             CLI（cli / plugin_cli / mobile_cli）、打包、codegen、dev、driver
templates/            应用模板与移动壳工程模板；frontend/ 为 demo 前端
```

### 1.4 四种运行模式

| 模式 | 入口 | 能力面 |
|---|---|---|
| GUI | `zig build run` / 应用可执行文件 | 全量原生能力 |
| headless | HTTP 服务（**仅绑 127.0.0.1**） | 与 GUI 同一 dispatch 链路，受 ACL 约束 |
| server | 浏览器 runtime 连本机 WS 会话 | 每会话独立路由；服务端帧不置掩码位 |
| MCP | stdio JSON-RPC（`zilt mcp`） | 工具级 ACL；resources / prompts / 工具级授权 |

**server TLS 不内置**（决策 D8）：headless/server 定位为内网/本机桥，TLS 由部署层反代（nginx/caddy）承担。

---

## 2. 平台能力矩阵

> 本矩阵由 `src/zilt/platform/interface.zig` 的 `Capability` 枚举与五份平台清单直接导出
> （77 项 × 5 平台；Windows 63 / macOS 51 / Linux 55 / iOS 30 / Android 28）。
> 两个**双向防漂移契约**在 `zig build test` 里强制：已实装项必须在清单里（防漏登记），
> 无实现证据的项不得登记（防虚报）。

### 2.1 窗口与外观（11）

| 能力 | Win | macOS | Linux | iOS | Android |
|---|:-:|:-:|:-:|:-:|:-:|
| `window` 窗口 | ✅ | ✅ | ✅ | ✅ | ✅ |
| `multi_window` 多窗口 | ✅ | ✅ | ✅ | ✅ | ✅ |
| `window_state` 窗口状态 | ✅ | ✅ | ✅ | — | — |
| `window_transparency` 透明 | ✅ | ✅ | ✅ | — | — |
| `titlebar_overlay` 覆盖式标题栏 | ✅ | ✅ | ✅ | — | — |
| `window_material` 材质（Mica/Acrylic） | ✅ | — | — | — | — |
| `window_mask` 窗口形状 mask | ✅ | ✅ | ✅ | — | — |
| `hide_on_focus_lost` 失焦隐藏 | ✅ | ✅ | ✅ | — | — |
| `window_key_bindings` 窗口级键绑定 | ✅ | ✅ | ✅ | — | — |
| `resize_dragging` 拖动改变尺寸 | ✅ | ✅ | ✅ | — | — |
| `prevent_overflow` 防溢出 | ✅ | ✅ | ✅ | — | — |

> macOS 走 `config.vibrancy`（NSVisualEffectView），与 Windows 的 `window_material` 不是同一能力，
> 故不混用枚举。
>
> 移动端 `multi_window` 的语义见 §2.8：Android = 多 Activity；iOS = UIScene，
> **iPad 可开第二 scene，iPhone 系统只允许一个**（`create` 如实返回 `{id:null}`）。

### 2.2 WebView 与内容面（16）

| 能力 | Win | macOS | Linux | iOS | Android |
|---|:-:|:-:|:-:|:-:|:-:|
| `webview_eval` 求值 | ✅ | ✅ | ✅ | — | — |
| `devtools` 开发者工具 | ✅ | ✅ | ✅ | — | — |
| `downloads` 下载 | ✅ | ✅ | ✅ | — | — |
| `data_partition` 数据分区 | ✅ | ✅ | ✅ | ✅ | — |
| `child_webview` 子 WebView | ✅ | ✅ | ✅ | — | — |
| `screenshot` 截图 | ✅ | ✅ | ✅ | — | — |
| `cdp` Chrome DevTools 协议 | ✅ | — | — | — | — |
| `find_in_page` 页内查找 | ✅ | ✅ | ✅ | — | — |
| `custom_protocol` 自定义协议 | ✅ | ✅ | ✅ | — | — |
| `csp` 内容安全策略 | ✅ | ✅ | ✅ | — | — |
| `real_scheme` 真实 scheme 资产 | ✅ | — | ✅ | — | — |
| `incognito` 无痕 | ✅ | ✅ | ✅ | ✅ | — |
| `background_throttling` 后台节流设置 | ✅ | — | — | — | — |
| `profile_settings` 配置档设置 | ✅ | — | — | — | — |
| `per_window_proxy` 每窗代理 | ✅ | — | ✅ | — | — |
| `per_window_user_agent` 每窗 UA | ✅ | ✅ | ✅ | — | — |

### 2.3 IPC 与资产（4）

| 能力 | Win | macOS | Linux | iOS | Android |
|---|:-:|:-:|:-:|:-:|:-:|
| `ipc_events` IPC/事件 | ✅ | ✅ | ✅ | ✅ | ✅ |
| `asset_server` 资产服务 | ✅ | ✅ | ✅ | ✅ | ✅ |
| `ipc_stream` 流式 channel | ✅ | ✅ | ✅ | — | — |
| `binary_ipc` 二进制 IPC（SharedBuffer / 帧化通道） | ✅ | ✅ | ✅ | — | — |

> v1.0.1-i：Windows 走 WebView2 SharedBuffer（共享内存零拷贝）；macOS / Linux 走**帧化 evaluate 通道**
> （ZBF1 帧：seq/total/chunk_len + 每帧 fnv1a32 校验，32 KiB/帧，JS 侧累积校验后发射同一
> `__zilt.sharedBuffer` 事件；旧的单次 base64 入口 `__ziltSharedBufferArrived` 保留为回退兼容；
> 边界：仍是 base64 文本传输、非零拷贝，见 `src/zilt/binary_frame.zig`）。
> iOS / Android 无二进制 IPC 通道（走一般 evaluate base64 路径/移动端契约）。

### 2.4 安全与数据（7）

| 能力 | Win | macOS | Linux | iOS | Android |
|---|:-:|:-:|:-:|:-:|:-:|
| `capability_acl` 能力 ACL | ✅ | ✅ | ✅ | ✅ | ✅ |
| `fs_scopes` 受限文件访问 | ✅ | ✅ | ✅ | ✅ | ✅ |
| `fs_watch` 文件监听 | ✅ | ✅ | ✅ | — | — |
| `sql`（默认 SQLite，可选 `engine`） | ✅ | ✅ | ✅ | ✅ | ✅ |
| `store` KV 存储 | ✅ | ✅ | ✅ | ✅ | ✅ |
| `http` HTTP | ✅ | ✅ | ✅ | ✅ | ✅ |
| `websocket` WebSocket | ✅ | ✅ | ✅ | ✅ | ✅ |

`store` 的加密形态：Windows DPAPI（`dpapi:` 前缀）/ Linux libsecret（`secret:`）/ macOS Keychain /
iOS Keychain / Android Keystore；失败时降级明文并记日志（桌面同语义）。

`sql` 引擎边界（v0.12.5）：默认 `engine` 为 `sqlite`（桌面系统/动态加载 SQLite、iOS 系统 `libsqlite3`、Android `SQLiteDatabase`），
与 v0.1.x–v0.12.4 完全兼容；可选 `engine` 为 `mysql` 或 `postgresql`（别名 `postgres`）时，五端统一走纯 Zig 线协议驱动包
（`packages/mysql-driver`、`packages/postgres-driver`，纯 TCP 无外部 C 库），此时 `db` 参数填连接 DSN（如
`'mysql://user:pass@host:3306/db'`、`'postgres://user:pass@host:5432/db'` 或 `host=... port=... user=...` 键值）。行集返回对象数组、
`execute` 返回 `{changes,last_id}`（PG `last_id` 恒为 0，需取回主键请在 SQL 写 `RETURNING` 并用 `query`）。连接/认证/查询失败明确返回
具体错误（`DriverConnectFailed` / `DriverAuthFailed` / `UnsupportedAuthMethod` / `UnsupportedTlsMode` / `DriverQueryFailed` 等），
绝不静默回退 SQLite。网络驱动 v1 为明文 TCP：生产公网请勿直连暴露端口；PG 非 `disable` 的 `sslmode` 与 MySQL
`caching_sha2_password` 非 TLS 全量认证会明确报错拒绝，详见 §4.11。移动端使用网络驱动时受系统网络权限与沙盒可达性约束（iOS ATS 原始 TCP 限制 / Android INTERNET 权限）。

### 2.5 系统集成（17）

| 能力 | Win | macOS | Linux | iOS | Android |
|---|:-:|:-:|:-:|:-:|:-:|
| `tray` 托盘 | ✅ | ✅ | ✅ | — | — |
| `tray_attach_window` 托盘挂窗 | ✅ | ✅ | ✅ | — | — |
| `menu` 菜单 | ✅ | ✅ | ✅ | — | — |
| `notification` 通知 | ✅ | ✅ | ✅ | ✅ | ✅ |
| `clipboard` 剪贴板 | ✅ | ✅ | ✅ | ✅ | ✅ |
| `drag_drop` 拖放 | ✅ | ✅ | ✅ | — | — |
| `dialog` 对话框 | ✅ | ✅ | ✅ | — | — |
| `autostart` 开机自启 | ✅ | ✅ | ✅ | — | — |
| `deep_link` 深链 | ✅ | ✅ | ✅ | ✅ | ✅ |
| `single_instance` 单实例 | ✅ | ✅ | ✅ | — | — |
| `global_hotkey` 全局快捷键 | ✅ | ✅ | ✅ | — | — |
| `shell` 打开/启动 | ✅ | ✅ | ✅ | — | — |
| `sysinfo` 系统信息 | ✅ | ✅ | ✅ | ✅ | ✅ |
| `theme` 明暗主题 | ✅ | ✅ | ✅ | — | — |
| `taskbar` 任务栏徽标 | ✅ | — | — | — | — |
| `monitor_current` 当前显示器 | ✅ | ✅ | ✅ | — | — |
| `power_events` 电源/会话事件 | ✅ | ✅ | ✅ | — | — |

> Linux 的任务栏徽标走 Unity launcher API（仅部分桌面环境生效），故不登记 `taskbar`。

### 2.6 运行模式、更新与分发（5 + 3）

| 能力 | Win | macOS | Linux | iOS | Android |
|---|:-:|:-:|:-:|:-:|:-:|
| `headless` 无头服务 | ✅ | ✅ | ✅ | — | — |
| `mcp` MCP | ✅ | — | ✅ | — | — |
| `webdriver` 自动化驱动 | ✅ | — | ✅ | — | — |
| `updater` 应用内更新 | ✅ | ✅ | ✅ | — | — |
| `packaging` 打包 | ✅ | ✅ | ✅ | — | — |
| `pe_resources` PE 资源改写 | ✅ | — | — | — | — |
| `authenticode` Authenticode 签名 | ✅ | — | — | — | — |
| `msix` MSIX 打包 | ✅ | — | — | — | — |

> macOS 有 `headless` 但无独立 `mcp`：MCP 面经 headless 复用同一实现，单独不登记。
> 移动端不做应用内更新（走 App Store / Play），也不做 headless/MCP/server。

### 2.7 移动端专属（14）

| 能力 | iOS | Android |
|---|:-:|:-:|
| `mobile` 移动专属动作（`mobile_fn`） | ✅ | ✅ |
| `share` 分享面板 | ✅ | ✅ |
| `haptics` 触觉 | ✅ | ✅ |
| `safe_area` 安全区 | ✅ | ✅ |
| `orientation` 方向 | ✅ | ✅ |
| `mobile_lifecycle` 生命周期 | ✅ | ✅ |
| `picker` 文档/照片选择 | ✅ | ✅ |
| `mobile_plugins` JS 插件宿主 | ✅ | ✅ |
| `geolocation` 单次定位 | ✅ | ✅ |
| `biometrics` 生物识别 | ✅ | ✅ |
| `native_plugins` 原生插件 | ✅ | ✅ |
| `barcode` 条码/二维码扫描 | ✅ | ✅ |
| `nfc` NFC NDEF 读/写 | ✅ | ✅ |
| `push` 远程推送（APNs / FCM） | ✅ | ✅ |

### 2.8 已登记但子能力受限

清单粒度只到枚举成员，整块能力的内部缺口另表登记（否则会出现「清单说支持、某个子能力不可用」的误判）：

| 能力 | 实际边界 / 受限子能力 | 替代路径 |
|---|---|---|
| `.fs_scopes`（移动端） | 仅 `appData`/`appConfig`/`appCache`/`temp`；`fs.watch`、`fs.readStream` 返回 `FsWatchNotAvailable`/`FsStreamNotAvailable`；用户目录 scope 返回 `ScopeUnavailable` | 用户文件走 `mobile.pick` / `mobile.save` / `mobile.pickFolder` |
| `.capability_acl`（移动端） | 只做**资源级**判定；**不替代**系统运行时权限（相机/定位/通知仍需系统弹窗） | `mobile.requestPermission`（仅 Android 有） |
| `.clipboard`（移动端） | v0.10.9：`text`/`html`/`files` 可用；`image` 返回 `ClipboardFormatUnavailable`（裸 RGBA 与平台图片对象之间的转换未接线） | — |
| `.mobile_plugins`（移动端） | **无进程隔离**（与页面同一 JS 上下文，不宣称沙箱）；只支持内置/预置插件，不支持运行时安装；entry 必须是自包含单文件（Blob URL 下相对 import 不可解析）；启动时全量载入内存，单插件源码 ≤512 KiB；插件能力 = `window.zilt.*` 面，无桌面那种反向 RPC 宿主代理 | 重计算/语言无关需求走后续 WASM 宿主评估（§6.9 方案 A） |
| `.picker`（移动端） | v0.10.9：`pick`（document/image）+ `save`（保存文件）+ `pickFolder`（选择文件夹）；均异步、单飞（并发第二个 `PickInProgress`）。iOS 保存以源文件名为准；Android 使用 `suggestedName` | — |
| `.barcode`（移动端） | 需相机权限：iOS 未决定时由 `AVCaptureSession` 触发系统弹窗，已拒绝返回 `BarcodePermissionDenied`；Android 进页面先申请，拒绝同码。模拟器无相机 → `BarcodeUnavailable`。Android 依赖 ML Kit bundled（APK 约 +3~4MB） | `mobile.pick` 选图后自行解码（应用层兜底） |
| `.barcode` / `.nfc` 的 CI 覆盖 | CI 只断言 **API 已注入**（`[ios]/[android] barcode api=true / nfc api=true`）：模拟器有虚拟相机、CoreNFC 也可能 `readingAvailable=true`，真开界面会一直等用户操作而挂住探针。**扫码解码与 NFC 读写必须真机手测**（清单见 ROADMAP 0.11.0a/b） | 真机验证 |
| `.nfc`（移动端） | iOS 需 `com.apple.developer.nfc.readersession.formats` entitlement（模板已写，App ID 需在后台勾选 NFC Tag Reading 并重签描述文件）+ `NFCReaderUsageDescription`；模拟器 `readingAvailable=false` → `NfcUnavailable`。Android 依赖 `NfcAdapter`（无 NFC 设备同码），reader mode 仅前台有效 | 真机验证读 / 写 |
| `.geolocation`（移动端） | 仅**前台单次**（`requestLocation`）；无后台/持续定位；权限拒绝返回 `PermissionDenied`，超时 15s；并发第二个返回 `LocationInProgress` | Android `requestPermission('location')`；iOS 首次调用弹系统授权 |
| `.biometrics`（移动端） | v0.10.9：默认仅**生物特征**（iOS `deviceOwnerAuthenticationWithBiometrics`；Android `BIOMETRIC_WEAK`）；`authenticate(reason, {allowDeviceCredential:true})` 可回退到设备密码/图案；`available()` 同步返回 `{available,type,deviceCredential}`，`authenticate()` 异步；错误码透传（iOS LAError / Android BiometricPrompt code） | — |
| `.native_plugins`（移动端） | 原生插件与应用同进程、同权限，**无沙箱**；插件必须在原生侧注册，命令结果经 `resolve` / `nativePluginResult` 异步回传；与 JS 插件宿主（`mobile_plugins`）是两套注册表。v0.12.3 起回调携带调用方窗口上下文（iOS `UIViewController` / Android `Activity`，含 `window_id` 与主线程标记），结果按 `requestId` 只回发起 webview；旧 ABI / 旧签名保留兼容 shim（见 §6.4） | iOS C ABI `zilt_native_plugin_register_ex`（新）/ `zilt_native_plugin_register`（旧）+ `resolve`；Android `Bridge.registerNativePlugin` + `NativePlugin.invokeWithContext`（默认委托旧 `invoke`） |
| `.dialog`（移动端） | **不登记**：同步 `window.zilt.dialog.*` 仍不桥接（`DialogNotAvailable`；`dialog_fn` 是同步模态契约，阻塞 UI 线程会死锁）。v0.12.2 新增**异步消息对话框** `window.zilt.mobile.dialog.message / confirm / ask`（返回 Promise；iOS `UIAlertController` / Android `AlertDialog` 主线程派发；不改变桌面同步语义，见 §6.4） | `mobile.dialog.*`、`mobile.pick` / `mobile.save` / `mobile.pickFolder`（见 §6.4 / §6.5） |
| `.sql`（移动端） | v0.12.0：iOS 系统 SQLite（`-lsqlite3` 静态链接）/ Android `SQLiteDatabase`（JNI）；`query` → 行集 JSON、`execute` → `{changes,last_id}`、`migrate` 事务化并写 `PRAGMA user_version`，与桌面同一契约；数据库路径由前端传入，仅应用沙盒可写路径可用（越界由 OS 拒绝 → `SqliteFailed`）；与桌面一致不额外做 SQL 能力级 ACL | — |
| `.websocket`（移动端） | v0.12.1：iOS `NSURLSessionWebSocketTask`（模板 Swift `ZiltWebSocketHub`）/ Android OkHttp WebSocket（JNI）；`window.zilt.ws.connect/send/close` + `wsEvent`（`id/kind/data/binary/code/err`）：文本 UTF-8、二进制 base64+binary:true、close/error 收尾释放映射；ACL 复用 `http` scope；`insecure_tls` 不支持；明文 `ws://` 在 Android 走 `NetworkSecurityPolicy` 预检（不支持明文 → `CleartextNotAllowed`），iOS 由 ATS（`NSAllowsLocalNetworking`）管理；系统信任链 | — |
| `.data_partition` / `.incognito`（iOS） | v1.0.1-e：`window.create({partition})` → `WKWebsiteDataStore dataStoreForIdentifier:`（确定性 UUID，持久化隔离）；`window.create({incognito})` → `nonPersistentDataStore`；`webview.clearStorage({partition})` 删除该分区存储（iOS 17+，运行时探测）。Android 无每窗存储/无痕 API，不登记；`clearStorage` 在 Android 忽略 `partition` 仅清全量（边界待 Android 对齐） | — |
| `.window_mask` / `.child_webview`（macOS） | v1.0.1-e：mask 为 `CALayer` alpha 渲染裁剪（命中区仍为窗口矩形）；子 webview 支持 create/remove/navigate/setBounds/focus/list/eval/reparent/setUserAgent/setBrowserAccelerators，浏览器加速键仅记录、子 CDP `NotSupported` | — |
| `.per_window_proxy`（macOS 不登记） | v1.0.1-e macOS 15 runner 实测：`WKWebsiteDataStore.proxyConfigurations` 是 WebKit 的 **Swift overlay** API（`Network.ProxyConfiguration`，无 ObjC 构造类；setter selector 存在但无法创建配置对象）。`window.create({proxy})` 仍创建独立 `WKWebsiteDataStore`（profile 隔离），代理不生效并记日志 | 需 Swift 桥接或系统私有 SPI；不虚报登记 |
| `.http`（三端） | `insecure_tls` 一律拒绝；`upload_resumable` 一律 `NotAvailable`；iOS `follow_redirects:false` 不支持；macOS `timeout_ms` 未强制 | 见 §6.6 |
| `.deep_link`（移动端） | 仅 `zilt://` 已实装；App Links / Universal Links 模板已生成，但需站点放置 `assetlinks.json` / `apple-app-site-association` 并**真机验证**才算生效 | — |
| `.window`（移动端） | v0.10.10 起：Android 多 Activity（`create`/`close`/`list` 全通）；iOS 已切 UIScene，`create` 经 `UISceneSessionActivationRequest` 激活新 scene，**iPad 可用、iPhone 返回 `{id:null}`**（系统单 scene）；场景激活走模板自带的 Swift 薄封装（公开 API `UISceneSessionActivationRequest(role:userActivity:options:)`，v0.10.11）；仅在未编入 Swift 的构建里回落到私有桥接 `_initWithSession:role:` | Android 第二窗口为独立 Activity/WebView；iOS 为独立 UIWindowScene |
| `.multi_window`（移动端） | v0.10.12：窗口表固定容量 8；`window.create` 表满时显式 reject `WindowLimitReached`（不再静默丢表/仍返回 id）；关闭 / Activity 销毁 / scene 断开后释放槽位，重建按**最小空闲 id**复用（1..=8）；iPhone 单 scene 仍按原语义返回 `{id:null}` | 减少并发窗口或复用已关闭窗口 |
| `.push`（移动端） | v0.11.1：`mobile.push.register({foreground})` → `pushNotification`（registration/message/token）。Android 模板未绑定 google-services.json → `PushUnconfigured`；iOS 模拟器无 APNs entitlement → `PushNotRegistered`/`PushPermissionDenied`；真机收推送按 `ZiltApp.entitlements` 注释开启 Push 能力 | 真机验证 |
| `.child_webview`（桌面） | v0.11.4：Windows / Linux 支持子 webview per-webview UA（Win Settings2 / Linux WebKitSettings）、浏览器加速键（Win Settings3；Linux 无对等 API 仅记录）、`reparent`（Win `SetParent` + 事件路由跟随 / Linux GtkOverlay 重挂）与子 webview 独立 CDP（仅 Windows，事件 `webviewsCdp` 与主 `webviewCdp` 隔离；Linux 返回 `NotSupported`）；macOS / iOS / Android 未实现子 webview（`SystemNotAvailable`，仅编译对齐；真机验证暂缓） | Windows / Linux 桌面 |
| `.window.open` 策略（`.hook`） | v0.11.4：Windows（WebView2 `NewWindowRequested`）与 Linux（WebKitGTK `decide-policy`）支持四态 `webview.new_window` + hook：事件 `webview.new_window {url,policy,request_id,is_user_initiated}` → `window.zilt.webview.onNewWindow(handler)` → `newWindowDecision`（`allow` 为 `new_window` 别名；缺省/抛错/5s 超时 fail-closed `deny`）。hook 立即 `put_Handled(1)`/`ignore` 而不持 deferral（持有会让 `window.open` 同步等待导致 JS 线程死锁；`window.open` 返回 null，允许决策后由后端异步开窗）；macOS / iOS / Android 未接新窗口策略（默认阻止，仅编译对齐） | 静态 `deny`/`external`/`new_window`；真机/桌面宿主验证 |
| `.store`（iOS 模拟器） | ad-hoc 签名下 Keychain 不可用（`SecItemAdd` 返回 `-34018`）→ 降级明文 | 真机验证 |
| `.mobile` 动作集 | **两端不对称**：共享 `share`/`haptic`/`pick`/`save`/`pickFolder` 与 v0.12.2 异步对话框 `mobile.dialog.message/confirm/ask`；Android 另有 `permissionStatus`/`requestPermission` | iOS 权限走系统弹窗 |
| `.fs_watch`（macOS） | `renamed_old` / `renamed_new` 不产生（kqueue 不区分 rename 与 delete+create）；added/modified/removed 已实装 | — |
| `.headless`（macOS） | 已实装；`.mcp` 经它复用，无独立登记 | — |

### 2.9 相对优势（相对 Tauri 2 / Wails 3）

> 完整差距与逐项判定见 [`COMPARISON_TAURI2_WAILS3.md`](COMPARISON_TAURI2_WAILS3.md)；本节只列优势。

- **桌面**：差分更新 + 健康回滚；AppImage 自包含 WebKit；Wayland 全局快捷键双路（portal + X11）；
  窗口形状 mask / 子 WebView；MCP（resources / prompts / 工具级 ACL）；Windows `printToPdf`；
  WebView2 四供应模式（download / embed / offline / skip）。
- **移动**：与桌面共用同一份 `ipc.runtime_js`、capability ACL、自定义命令；统一异步 picker；
  Keychain/Keystore 加密 store 语义一致；安全区/方向/生命周期/主题事件两端对齐；
  **多窗口两端对等**（Android 多 Activity / iOS UIScene），且事件按 window_id 路由、第二窗口不串事件。
- **横向**：插件语言无关（进程外 MCP stdio，任意语言实现），宿主代理把 fs/http 收口到 ACL；
  同一套 CLI 覆盖桌面打包、移动壳工程、插件运维、更新签名。

### 2.10 明确不做

- H19 WebExtensions（仅 WebView2 实验探针，advisory，不排期）。
- server TLS（D8：外层反代承担）。
- 移动端：桌面式进程外插件 / headless / MCP / server / 应用内更新 / WebDriver 真机自动化（移动端 JS 插件宿主见 §6.9，窗口能力边界见 §2.8）。
- GTK3 legacy 立即移除（D7：保留至少一个发行版周期）。
- 外部安全审计（R-7：按运行手册完成 0.13.x 深度审计执行与整改闭环，见 [`docs/security/AUDIT-2026-12-26.md`](security/AUDIT-2026-12-26.md)；**独立第三方认证外审未委托/未执行**，仍为如实保留的弹性项，不得宣称已外审）。

---

## 3. 安全模型

> 定位：**内部自查 + 按运行手册的深度审计执行**（决策 D-0.6.4：solo 维护，对标 Tauri 的外审项做自审；0.13.6 已完成非第三方深度审计，独立第三方外审仍未委托）。
> 方法：按信任边界枚举攻击面 → 逐项对照缓解与证据 → 残余风险显式记录，不假装不存在。

### 3.1 信任边界与攻击者

| # | 边界 | 两侧 | 跨界通道 |
|---|---|---|---|
| B1 | 页面 ↔ 框架 IPC | 前端 JS（任意来源）↔ Zig dispatch | `invoke`（可隔离密封）/ `emit` / `channel` / 二进制 IPC |
| B2 | 框架 ↔ OS 资源 | dispatch ↔ fs/http/shell/sql/store | capability scope 校验后的系统调用 |
| B3 | 应用 ↔ 第三方内容 | 应用 origin ↔ 导航/iframe/新窗口/外链 | 导航白名单、权限请求、NewWindow 策略 |
| B4 | 更新链 ↔ 本机执行 | 更新服务器 ↔ updater staging/替换 | HTTPS 下载 + ed25519 验签 + staging 原子替换 |
| B5 | 本机其他进程 ↔ 应用 | 任意本机进程 ↔ 单实例/深链入口 | 第二实例参数（WM_COPYDATA / argv） |
| B6 | 构建/分发 ↔ 运行时 | 构建期配置（flavor/capabilities）↔ 运行时 | 编译期嵌入的资产与安全配置 |
| B7 | 自动化/无头面 ↔ dispatch | MCP 客户端 / 浏览器 ↔ 同一 dispatch | headless HTTP（仅 127.0.0.1）/ WS 会话 / MCP stdio |
| B8 | 插件进程 ↔ 宿主 | 第三方插件子进程 ↔ plugin_host | MCP stdio 行协议 + 反向 `zilt/fs`/`zilt/http` |

攻击者画像：**A1** 恶意/被攻破前端（XSS、依赖投毒、远程页面）· **A2** 本机低权限进程 ·
**A3** 网络中间人 · **A4** 恶意更新服务器 · **A5** 构建期注入者 · **A6** 本机自动化调用者 ·
**A7** 恶意/被攻破插件（v0.7.6 起）。

### 3.2 威胁与缓解

**B1 页面 ↔ 框架 IPC**

| 威胁 | 缓解 |
|---|---|
| T1.1 不可信来源调用命令 | `isTrustedSource` 先判来源（`file:`/`data:`/`blob:` 一律不可信，非 http(s) 必须显式登记 `app_schemes`），再查 capability；远程 origin 需显式 `remote_origins` |
| T1.2 来源伪装（lookalike/凭据注入） | origin 解析拒绝控制字符/反斜杠/`@`/`%`，端口必须显式匹配，大小写归一 |
| T1.3 deny 名单被 capability 覆盖 | `deny_commands`/`deny_events` **先于**任何 capability 匹配 |
| T1.4 窗口间越权 | capability 按 `windows` 标签匹配；事件回读按 `receive_events` 独立授权 |
| T1.5 invoke 载荷伪造 | isolation 模式（opt-in）：随机 origin 隔离 iframe 持钥签名（HMAC-SHA256 + canonical JSON + 512 槽 nonce 防重放），明文 invoke 一律拒绝 |
| T1.6 二进制帧篡改/重放 | 帧带 FNV-1a32 校验和（**防损伤不防攻击**），真实性由 isolation 层承担 |
| T1.7 SharedBuffer 越界使用 | 缓冲在事件返回后失效，由 runtime 桥同步消费并回传 checksum |
| T1.8 控制帧泄漏进应用回调 | credit 控制帧在 runtime 内终态处理（v0.6.4 修复） |
| T1.9 原型链篡改劫持 `window.zilt` | `freeze_prototype`（opt-in）冻结内建原型 |

**B2 框架 ↔ OS 资源**

| 威胁 | 缓解 |
|---|---|
| T2.1 fs 越权路径（`..`/绝对路径/盘符/UNC/ADS/NUL） | 一律相对 scope 根解析：`isSafeRelative` 拒绝逃逸段 + `joinChecked` 归一化后再拒 `PathEscape` |
| T2.2 scope 文本匹配与真实路径的缝隙 | 两层分工：scope 是**文本层**（glob/前缀），路径安全是**解析层**（真实解析+逃逸拒绝），契约由单测锁定 |
| T2.3 shell 任意命令 | shell scope 按 `argv[0]` 精确匹配（`shell:git` 不放行其它解释器） |
| T2.4 http 越权目标 | http scope（含 ws/wss）URL 前缀匹配 |
| T2.5 敏感数据明文落盘 | store 加密（DPAPI / libsecret / Keychain / Keystore），前缀标记 + 混合形态兼容 |
| T2.6 SQL 注入面 | 参数化查询；migrate 事务化失败整体回滚 |
| T2.7 响应头/CSP 注入 | `validateHeaders` 拒绝 CRLF/NUL + 保留头（CSP/Content-Type 等）不可被应用覆盖 |

**B3 应用 ↔ 第三方内容**

| 威胁 | 缓解 |
|---|---|
| T3.1 导航逃逸 | 仅应用 origin / dev origin / 显式 `navigation_origins` 放行；其余按 `external_links`（deny / 系统浏览器 / allow）；`javascript:` 等非 web URL 一律 deny |
| T3.2 新窗口绕过 | NewWindowRequested 三策略（deny / 同窗口 / 新窗口）由应用声明 |
| T3.3 敏感权限滥用 | 权限请求默认 **deny**，逐类 opt-in（含 other_sensors） |
| T3.4 自定义协议面滥用 | 只服务应用注册的 scheme；导航类请求全链可达但经导航策略 |
| T3.5 远程页面拿本地 IPC | 默认禁 IPC，需 capability `remote_origins` 显式白名单 |

**B4 更新链**

| 威胁 | 缓解 |
|---|---|
| T4.1 更新包被篡改/投放 | ed25519 清单验签（公钥编译期/CLI 注入）+ staging + 原子替换；工具链 `zilt-keygen`/`zilt-sign`/`zilt-diff` |
| T4.2 差分补丁越界写 | patch 块对齐（v0.3.19 修复）+ 应用时长度/边界校验 |
| T4.3 坏更新导致不可用 | 健康确认（新进程存活 ≥N 秒且退出码 0）+ 失败 `rollbackToBackup`（Windows helper / Linux `--zilt-restart` 同语义） |
| T4.4 更新提示骚扰/降级攻击 | `skipVersion` 覆盖式持久化 + channel（stable/beta）分离 |

**B5 本机其他进程**

| 威胁 | 缓解 |
|---|---|
| T5.1 第二实例参数伪造 | `single_instance_key`（opt-in）：载荷升级为 `zilt1\|<nonce>\|<hmac>\|<payload>`，明文/篡改一律丢弃；macOS `$TMPDIR` flock、Linux 单实例锁 |
| T5.2 应用数据目录篡改 | 数据目录按 `app_id` 命名空间（flavor 可分离）+ 敏感值加密 |
| T5.3 深链参数注入命令 | 深链只作为 `deepLink` 事件载荷转发应用，框架不执行 |

**B6 构建/分发**

| 威胁 | 缓解 |
|---|---|
| T6.1 flavor 配置注入意外字段 | RFC 7396 语义固定；`flavors` 表唯一性 + `extends` 循环/重复 app_id 显式报错 + semver 校验 |
| T6.2 capability 清单与实现漂移 | 构建期生成 capabilities.json + 双向防漂移契约（L8）+ `zig build gen` 刷新 |
| T6.3 资产嵌入被调包 | 内容寻址资产表（重算两次确保清单进 exe）；gzip 预压缩嵌入 |
| T6.4 第三方前端库投毒 | 框架侧不设防（R-1）；提供 CSP + `cspHash` 让应用锁定脚本 |

**B7 自动化/无头面**

| 威胁 | 缓解 |
|---|---|
| T7.1 本机进程连 headless 越权 dispatch | 仅绑 127.0.0.1；能力面与 GUI 同一 dispatch（受 ACL 约束）；TLS 由外层反代（D8） |
| T7.2 MCP 工具面越权 | 工具级 ACL（HTTP + stdio + resources + prompts） |
| T7.3 server WS 会话串扰 | 每会话独立路由 + 迟到 emit 墓地；服务端帧无掩码（RFC 6455 正确性） |
| T7.4 WebDriver 面滥用 | `ZILT_AUTOMATION=1` env 门（默认关）；automation 视图带 `is-controlled-by-automation` 构造属性 |

**B8 插件进程 ↔ 宿主**（详见 §4）

| 威胁 | 缓解 |
|---|---|
| T8.1 插件绕过宿主代理直接 syscall | **不设防**（R-8，协作式边界）：同用户权限子进程，只有 OS 级沙箱可阻断 |
| T8.2 经 `zilt/fs` 越权读 | 三层校验：`Scope.fromName` → `isSafeRelative` → `scope/path` 命中 manifest glob；读写 32 MiB 上限 |
| T8.3 经 `zilt/http` SSRF | 仅 http(s)；完整 URL 命中 glob；方法白名单；请求/响应 8 MiB、超时 ≤15s、重定向关闭 |
| T8.4 插件伪造事件 | 事件名必须 ∈ `provides.events`；只转 JS `pluginEvent`，不进 Zig 事件分发 |
| T8.5 插件命令冒充 | `provides.commands` 白名单 + `tools/list` ⊆ provides 装载校验 + `deny_commands` 两层 |
| T8.6 协议帧洪泛/超长行 | reader 队列上限 8 行（丢最旧）；单行上限 48 MiB；调用超时 10s；空闲回收 120s；退出 SIGTERM→kill |
| T8.7 stdout 注入宿主请求 | 只按 JSON-RPC 帧解析；反向 method 白名单（fs/http/settings），未知 method 回 `MethodNotFound`；响应 id 只回发起行 |
| T8.8 插件供应链（被篡改/替换） | `plugins.lock.json` 记 manifest/树 sha256 + 权限快照；`plugin verify` 重算比对；`update` 权限变化需 `--yes` |
| T8.9 registry 投毒 | 配 `ZILT_PLUGIN_REGISTRY_PUBKEY` 后强制 ed25519 验签；权限不自动信任；`checksum` 落位前校验 |
| T8.10 崩溃风暴/资源耗尽 | 1s/2s/4s 退避 + 5 分钟内 3 次上限 → `disabled` |
| T8.11 设置存储越界/半截写 | 键名白名单；固定目录；schema 编译期限深/限类型；文件 64 KiB/单值 16 KiB/128 键/数组 256 项；临时文件 + 原子替换；损坏 JSON 拒绝加载 |
| T8.12 设置被当 secret store | 文档显式声明；密钥只从环境变量读；日志/结果不落密钥 |
| T8.13 菜单 id 伪造 | id 限定 `plugin:<name>:<id>`；点击只经 `Host.resolveMenuCommand`；命令必须在 provides；禁用插件不出现在菜单 |
| T8.14 菜单点击阻塞 UI | 点击只做解析+复制字符串，阻塞的 `Host.invoke` 交给 detached worker |
| T8.15 registry v2 元数据投毒/路径逃逸/降级安装 | v2 强校验 checksum/`min_zilt`/sandbox/categories；相对 `repo` 只按 registry 基准解析；publish 离线且版本严格递增 |
| T8.16 官方插件绕过代理直连 | 源码守卫拒绝 `fetch`/`node:http(s)`/`node:fs`/`child_process`；manifest 权限最小化 |
| T8.17 沙箱 argv 包装回归 | 装载期检测到的 bwrap / sandbox-exec 包装**实际应用到 spawn argv**；`sandboxMode` 与真实执行路径一致 |

### 3.3 密码学使用

| 用途 | 算法 | 备注 |
|---|---|---|
| invoke 密封签名 | HMAC-SHA256 | 密钥 `isolation.key_hex`（32 字节），会话随机 origin |
| 单实例载荷密封 | HMAC-SHA256 | 复用 isolation 基建；密钥 `single_instance_key` |
| 更新清单验签 | Ed25519 | `zilt-keygen` / `zilt-sign` / `zilt-diff` |
| 通道帧完整性 | FNV-1a32 | **非安全校验**，只防传输损伤 |
| 二进制 IPC 契约校验 | 字节和 + checksum | 跨语言契约测试 |
| CSP 脚本白名单 | SHA-256（`'sha256-…'`） | 引擎侧执行 |

不使用自研密码学原语；不使用无随机 nonce 的确定性签名；不使用 MD5/SHA1。

### 3.4 残余风险（显式记录）

| # | 风险 | 立场 |
|---|---|---|
| R-1 | 供应链：应用引入的前端依赖运行期任意执行 | 文档化；框架无法区分「作者有意」与「依赖投毒」；应用侧用 CSP + `cspHash` + 白名单 |
| R-2 | `dev_relaxed` 仅靠构建模式判定 + dev_url 存在 | 可接受：Release 恒 false；发布一律 ReleaseFast |
| R-3 | headless/server/MCP 无 TLS | D8 决策：本机/内网桥 + 外层反代 |
| R-4 | FNV-1a32 校验和防损伤不防攻击 | 防篡改场景走 isolation 密封 |
| R-5 | AppImage 随包 WebKit 的沙箱取决于发行版构建 | E2E 显式探测 `SANDBOX_SUPPORT`/`SANDBOX_ACTIVE`；高安全场景用发行版包 |
| R-6 | 单实例未配置 key 时参数明文转发 | opt-in 文档化：暴露深链/多实例面时必须配置 `single_instance_key` |
| R-7 | 未做第三方独立外部安全审计 | 内部自查交付，外审为弹性项；v0.11.6 归档 [`AUDIT-2026-12.md`](security/AUDIT-2026-12.md)，0.13.6 按运行手册完成深度审计执行与整改（[`AUDIT-2026-12-26.md`](security/AUDIT-2026-12-26.md)，11 项发现全部修复）；**独立第三方外审未委托/未执行，不得宣称已外审** |
| R-8 | 插件宿主代理是**协作式边界** | 不得宣称「已隔离」；`sandboxMode` 如实上报 `cooperative`/`job`/`bwrap`/`sandbox-exec`；MAS 下不运行插件 |

### 3.5 安全自查清单（摘要）

逐项核对表按面分组，**每条 = 需求 + 实现位置 + 验证证据 + 结论**；当前 42 项以上：绝大多数 ✅
（证据可复现），少数 ⚠️ 全部是已拍板的决策性残余风险（R-1/R-3/R-5/R-6），**无未实现或漂移项**。

| 面 | 覆盖内容 |
|---|---|
| A. IPC 授权面 | 默认拒绝、deny 优先、来源信任、origin 抗伪装、窗口/方向隔离、清单不漂移、运行时授权可撤销 |
| B. 资源 scope | 路径逃逸全拒绝、scope opt-in 不静默扩大、glob 语义锁定、文本层与解析层分工、运行时授权合并、shell 精确匹配 |
| C. 内容安全 | CSP 可配且保留头不可覆盖、头注入拒绝、内联脚本 hash、导航白名单、isolation 加固、原型冻结、敏感权限默认拒、DevTools 发布面默认关 |
| D. 数据与机密 | store 可加密落盘、SQL 参数化、数据目录按 app_id 隔离、WebView 分区/无痕 |
| E. 更新链 | 清单验签、staging 原子替换、健康确认+回滚、差分补丁边界、skip/channel |
| F. 本机边界 | 单实例密封、headless 仅回环、会话隔离、MCP 工具 ACL、automation 默认关、runtime JS 语法门禁 |
| G. 分发与构建 | flavor 合并语义与校验、资产进 exe、AppImage 沙箱探测、包签名实签实校、供应链工具面 |
| H. 密码学卫生 | 只用 std.crypto/平台原语、非安全校验不冒充安全、nonce 有界防重放 |
| I. 插件平台 v2 | manifest 严格校验、设置存储边界、密钥不走设置、菜单路由、registry v2 强校验、官方插件代理约束、沙箱 argv 真应用 |

---

## 4. 插件体系

> **ADR（v0.7，已采纳）**：插件 = **独立进程**，通过 stdio 上的 MCP 子集协议与宿主通信。
> 被否方案：静态编译期注册（第三方无法独立分发）、动态 dlopen（Zig 无稳定 ABI，跨版本脆断）。
> 精确字段与 API 见 [`PLUGIN_API.md`](PLUGIN_API.md)。

### 4.1 模型与三层 ACL

1. **装载校验**：manifest `provides` 与应用 `deny_commands` 冲突 → 拒绝装载；
   `tools/list` 返回的工具名必须 ⊆ `provides.commands`。
2. **调用拦截**：`deny_commands` 动态拦截（含 `插件名.*` 通配）。
3. **路由白名单**：只允许显式声明的命令；未知方法回 `MethodNotFound`。

命令路由：`zilt.invoke("<插件名>.<命令名>")` 进既有 dispatch，经 capability ACL
（插件权限 ∩ 应用 capability，deny 名单仍最先）。

### 4.2 manifest（`zilt-plugin.json`）

| 字段 | 说明 |
|---|---|
| `name` | `[a-z][a-z0-9-]*`（≤32）；前端调用名前缀 |
| `version` | semver（恰三段，可带 `-pre`/`+build`） |
| `platforms` | `windows`/`linux`/`macos` 子集；声明的每个平台必须有 entry |
| `entry` | 各平台可执行入口（相对插件根）；Node 脚本直接给 `.mjs`/`.js` |
| `provides.commands` | 前端可见命令白名单（可带 `input`/`output` JSON Schema） |
| `provides.events` | 插件可发出的事件白名单（可带 `payload` schema） |
| `subscribes` | 订阅的宿主事件 |
| `permissions.fs/http` | 资源 scope；**经宿主代理执行** |
| `sandbox` | `optional`（默认）/ `required`（`auto` 档按 `strict` 处理） |
| `contributes.menus` | 原生 app/tray 菜单贡献 |
| `contributes.settings` | 设置 JSON Schema 子集 |
| `platformSupport` | 可选五端支持矩阵：`windows`/`macos`/`linux`/`ios`/`android` → `{level, notes?}` |

**平台支持声明（v1.x 纯追加，与 `entry` 分离）**：`platforms`/`entry` 只描述进程外子进程入口支持的平台
（进程外 `Platforms` 枚举仍仅桌面三端）；`platformSupport` 的 `level` 取 `full`/`partial`/`none`
（`partial` 必填非空 `notes`；进程外平台不可标 `none`）。未列出的平台默认按“在进程外 `platforms` 中 → `full`，
否则 `none`”推导。`provides.commands` 对象元素可选 `platforms` 声明命令级平台子集（非空不重复，且对应顶层有效
`level` 非 `none`）。纯函数查询：`m.supportFor(p)` 与 `m.commandSupportsPlatform(cmd, p)`。

**统一调用路由与 JS 运行时解析**：前端 `window.zilt.invoke('<name>.<cmd>', args)` 在桌面走进程外插件；当后端未命中
返回 `UnknownCommand` 且方法严格形如 `<plugin>.<command>` 时，若当前平台原生插件表（`nativePlugins.list`）存在同名插件
且声明该命令则透明转发 `nativePlugins.invoke`，否则原样抛原始 `UnknownCommand`（`__zilt.*` 内置调用不进入回退）。
`.mjs`/`.js` 解释器解析顺序：环境变量 `ZILT_PLUGIN_NODE` → 宿主可执行文件旁 `runtimes/node/node`（或同级 `node`）→
系统 PATH 的 `node`；所有沙箱模式统一生效，入口缺失/解释器缺失在插件日志中给出具体路径与配置提示。

未知字段拒绝（防漂移）。Schema 只影响**类型生成**（`frontend/bindings/plugins/<name>.ts`），
不影响运行。支持子集：`object/properties/required`、`string`、`number/integer`、`boolean`、
`array/items`、`enum`、`nullable`；其它关键字忽略。

**菜单贡献**：`location` = `app` / `tray`；`id` 插件内唯一；`command` 必须在 provides 内；
内部路由 id 为 `plugin:<name>:<id>`，点击在 detached worker 执行；装载完成触发平台菜单重建。

**设置**：`<appData>/plugins/<name>/settings.json`；默认值读取时合并不强制写盘；写入临时文件 +
原子替换；上限文件 64 KiB / 单值 16 KiB / 128 键 / 数组 256 项 / 嵌套 8 层。
**不是 secret store**——令牌/密钥用环境变量。前端 API：`window.zilt.plugins.settings(name)` /
`setSetting(name, key, value)`；插件内反向 RPC `zilt/settings`（`get`/`set`/`all`）。

### 4.3 行协议（MCP stdio 子集）

一行一条 JSON-RPC（`\n` 分帧），**每个响应必须单行**：

```
→ initialize → tools/list → tools/call
← result.content[0].text = 命令结果的 JSON 字符串（宿主原样交给 dispatch 解析）
```

工具调用超时 20s；插件 stderr 逐行进 `zilt.log`（`[plugin:<name>]` 前缀）；空闲回收默认 120s；
应用退出 on_drop（SIGTERM → kill）。新构建 exe 的 Defender 首扫描可达 2–10s，故 initialize 握手给 20s。

### 4.4 宿主代理（`zilt/fs` / `zilt/http`）

插件**反向**发 JSON-RPC 请求，宿主投递到 worker 池执行：

**zilt/fs**：`op` = read/write/list/stat；支持 `offset`/`len` 区间读、`append` 追加、
`stream:true`（按 `proxy_chunk_bytes`，默认 64 KiB 逐块）；
scope 取值同桌面（appData/appConfig/appCache/home/desktop/documents/downloads/pictures/videos/temp/exe）；
读/写上限 32 MiB。

**zilt/http**：方法 GET/POST/PUT/PATCH/DELETE/HEAD；仅 http(s)；完整 URL 必须命中 glob；
请求/响应体 8 MiB；超时 ≤15s；**重定向关闭**（3xx 原样返回）；`stream:true` 先发
`zilt/proxy-chunk` 再回 `{status,len,chunks}`。

错误帧统一 `{"jsonrpc":"2.0","id":N,"error":{"code":-32010,"message":"<名称>"}}`；
错误名：`BadRequest` `UnknownOp` `UnknownScope` `PathEscape` `ScopeDenied` `ScopeUnavailable`
`TooLarge` `NotFound` `IoFailed` `Blocked` `BadUrl` `Unsupported` `Unavailable` `Timeout`
`MethodNotFound` `UnknownSettingKey` `InvalidSettingValue` `SettingsTooLarge` `InvalidSettingsFile`
`SettingsIo` `Cancelled` `Busy`。

**线程/并发**：reader 线程只解析帧；fs/http/settings 投入有界 worker 池（每插件 4、全局 16）；
队列满立即回 `Busy`；写 stdin 的响应/通知经同一把写锁，单行原子。
**取消**：`zilt/cancel{id}` → 被取消请求回 `Cancelled`；实现是协作式（排队/执行前后检查标志）。

**残留限制**：HTTP 不继承应用的系统代理/自定义证书；Linux/macOS 响应体在下载完成后才做大小校验；
URL glob 是文本匹配（`https://host/*` 只匹配单段，跨路径用 `/**`）。

### 4.5 事件面

- 插件 → 宿主：`{"method":"zilt/plugin-event","params":{"event","payload"}}`，事件名必须 ∈
  `provides.events`；宿主转成 JS 事件 `pluginEvent {event, payload}`。
- 宿主 → 插件：`{"method":"zilt/host-event","params":{"event","payload"}}`，仅 `subscribes` 命中项。

### 4.6 生命周期与崩溃监督

懒启动（首个命令触达时 spawn）→ initialize 握手 → tools/list 校验 → 命令循环 → 空闲回收 / on_drop。

| 项 | 行为 |
|---|---|
| 崩溃检测 | stdout EOF → 取退出码/信号，区分正常退出与崩溃 |
| 退避重启 | 1s / 2s / 4s；5 分钟窗口内最多 3 次 |
| 超限 | 状态 `disabled`，后续调用 `PluginDisabled`；`plugins.restart(name)` 或重启应用恢复 |
| 事件 | `pluginCrashed {name,code,signal}`、`pluginRestarted {name,attempt}`、`pluginDisabled {name,reason}` |
| 日志 | `<appData>/plugins/<name>.log`，4 MiB × 3 轮转 |
| 状态快照 | `<appData>/plugins/state.json`（原子替换） |

前端：`window.zilt.plugins.status()` → `[{name,state,pid,restarts,lastError,sandboxMode,inflight}]`，
`state` = `stopped|running|restarting|disabled`。

### 4.7 开发回路与分发运维

```sh
zilt plugin new my-plugin        # 脚手架：manifest + Node 入口 + bin shim + README（默认模板）
zilt plugin new my-ts --ts       # TS SDK 模板（@zilt/plugin-sdk，见 §4.11）
zilt plugin new my-zig --zig     # Zig plugin-kit SDK 模板（见 §4.11）
zilt plugin check my-plugin      # manifest + entry 校验（exit 0/1）
zilt plugin dev my-plugin        # 独立 MCP 宿主：握手 + tools/list，watch 变更即重握手
zilt plugin dev my-plugin --call 'hello={"name":"zilt"}' --no-watch
zilt plugin test my-plugin       # 跑 zilt-plugin.test.json；失败 exit 1
```

`zilt-plugin.test.json` 支持 `expect.text`（比对 `content[0].text`）与 `expectError`
（比对 `error.message`，即代理错误名）。

| 运维命令 | 行为 |
|---|---|
| `plugin list [--json]` | 递归扫描 `plugins/**` + lock：name/version/权限/lock 状态 |
| `plugin add <src\|name[@ver]>` | 安装并写 `plugins.lock.json`；registry 短名自动查索引 |
| `plugin update <name\|--all> [--rev] [--yes]` | 重新解析来源 → 权限 diff → 落位 → 更新 lock |
| `plugin remove <name> [--force]` | 删目录 + lock 条目；仍被 `Config.plugins` 引用时拒绝 |
| `plugin verify [--json]` | 重算树哈希/清单哈希 + 权限快照比对 |
| `plugin search [kw]` / `info <name>` | 查静态 registry（v1 兼容 / v2 元数据） |
| `plugin publish <dir>` | 离线生成 registry v2 条目（`--out` / `--registry`） |
| `plugin logs <name> [-f]` / `status` | 打印/跟随日志；读状态快照 |

`--json` 走 **stdout**（人读信息走 stderr），便于 CI 管道。

**`plugins.lock.json`**（项目根，建议提交）：`dir` / `source` / `rev` / `manifest_sha256` /
`tree_sha256` / `permissions` / `installed_at`。
**树哈希规范**：相对路径 `/` 分隔按字节序排序；排除 `.git/`、`node_modules/`、`plugins.lock.json`；
**符号链接拒绝**；每文件 `path\0sha256hex\0` 依次喂入外层 sha256；clone 用 `core.autocrlf=false`。

**升级语义**：权限新增/删除逐条打印；**有差异且未 `--yes`（或 `ZILT_PLUGIN_PERMISSIONS=allow`）则中止且不改磁盘**；
落位用「旧目录 → `.zilt-old` → 新目录」可回滚替换。

#### registry v2 预编译平台 `targets`（v1.x 纯追加）

版本条目可声明可选 `targets`：`[{target: "<os>-<arch>"|"macos-universal", url, sha256: "sha256:<64hex>", tree_sha256?}]`。`url` 支持相对 registry 路径或绝对 http(s) URL。
`plugin add` / `plugin update`（走 registry 时）优先安装匹配当前平台的预编译 zip（精确 `<os>-<arch>` > macOS 的 `macos-universal`）：
先验 zip 字节 `sha256`，再经内置安全解包器（防 Zip Slip/符号链接/炸弹/CRC 错误、恢复执行权限）解压，校验 `zilt-plugin.json` 名一致与权限确认后落盘；
落盘 `lock.tree_sha256` 仍写实际工作树 `treeHashPath`（`plugin verify` 兼容），并记录可选 `target`、`archive_sha256`（非空才写）。未命中 target 时回退 `repo` 源码安装。
离线发布：`zilt plugin publish <dir> --target <os-arch>=<本地 zip>`（可重复，可选 `--target-url-prefix <前缀>`）。`verifyTransition` 禁止篡改或删除已发布的 `targets` 条目。

### 4.8 registry（零托管）

一个静态 JSON（git 仓库 / Pages / raw URL / 本地文件）。读取兼容 `version:1`，publish 与渲染始终输出 v2：

```json
{ "version": 2, "updated_at": "…", "plugins": [{
  "name": "github", "description": "…", "repo": "https://…", "categories": ["network"],
  "versions": [{ "version": "0.1.0", "rev": "v0.1.0", "checksum": "sha256:<64 hex>",
                 "permissions": {"fs": [], "http": ["https://api.github.com/**"]},
                 "min_zilt": "0.8.3", "sandbox": "optional", "description": "…" }] }] }
```

- `ZILT_PLUGIN_REGISTRY`：registry 位置；未设置时用内置占位默认值。
- `ZILT_PLUGIN_REGISTRY_PUBKEY`：配置后**强制验签** `registry.json.sig`（ed25519 over 字节，hex 或 base64）。
- `min_zilt` 是**硬门槛**；registry 里的权限**不自动信任**（非空需 `--yes`）；`checksum` 落位前校验。
- 相对 `repo` 以 registry 位置为基准解析。

**多源与版本约束（v0.13.0，向后兼容单源）**

- `ZILT_PLUGIN_REGISTRIES`：多源列表，`;` 或换行分隔（不拆 `,`/`:` 以免破坏 URL 与 Windows 盘符），支持 `loc|pubkey` 给单个源钉公钥。按列表顺序定优先级：同名插件由首个声明它的源提供（`search` 按插件名去重不重复输出）；**拉取/可达性失败**回退下一源，**验签失败或索引格式非法立即整体拒绝**（不静默换源绕过验签）。未设置时回退 `ZILT_PLUGIN_REGISTRY`（再回退内置占位默认地址）。
- 版本约束：`plugin add name@<range>` / `info name@<range>` 支持 semver 范围：`^1.2.3`（含 `0.x` 规则）、`~1.2.3`、`=1.2.3`、比较子交集 `>=1.0.0 <2.0.0`、并集 `||`、部分版本 `1.2`/`1.x`、通配 `*` 与闭区间连字符 `1.0.0 - 2.0.0`。`pickConstraint` 与 **`min_zilt` 硬门槛叠加**选最高兼容版本；无版本满足 `min_zilt` 时明确拒绝并提示 `需要 Zilt >= ...`。`plugin update` 默认在 lock 的 `constraint` 内升级（未显式 `--rev` 时拒绝低于已装版本的降级回滚）。

**索引验签链与公钥轮换（v0.13.0）**

- `ZILT_PLUGIN_REGISTRY_PUBKEY`：除单把 hex/base64 公钥外，支持以逗号/分号/空白分隔**多把受信公钥**（keyring）。验签在任一受信公钥 + 任一随附签名匹配时通过（轮换重叠窗口：新旧公钥并存期互不阻断），命中公钥 sha256 前 8 字节的 hex 指纹记入 lock 并供审计。
- `.sig` 双格式：兼容原 64 字节签名的 hex/base64 文本，也接受多签信封 `{"version":1,"alg":"ed25519","signatures":["<hex/base64>", ...]}`（轮换期一份索引同时携带新旧两把签名）。

**publish 签名、防回滚与 lock 来源摘要（v0.13.0）**

```text
zilt plugin publish <dir> [--out f] [--registry r] [--sign-key <seed|file>] [--sequence <n>]
zilt plugin registry verify <loc> [--pubkey keys] [--sig f] [--prev old-loc] [--require-signature] [--json]
zilt plugin registry sign <file> [--key seed[,seed2]] [--out sig-file]
```

- `plugin publish` 仍是离线生成 v2 索引、要求版本严格高于既有最高版本；`--sign-key`（或 `ZILT_REGISTRY_SIGN_KEY` / `ZILT_SIGN_KEY`）用 32 字节种子（hex/base64，与 `zilt-keygen` 的 `SECRET_KEY_HEX` 一致）对索引原始字节签名并原子写 `<registry>.sig`，多种子（逗号分隔）写多签信封。未提供密钥但目标已有旧 `.sig` 时输出过期警告。
- 防回滚双保险：可选顶层 `sequence`（正整数单调递增，`publish` 在非零时自动 `+1`，`--sequence` 显式值必须更大）；`plugin publish` 写前与 `plugin registry verify --prev` 运行 `verifyTransition`：拒绝旧插件删除（`PluginRemoved`）、已发布版本消失（`VersionRemoved`）、已发布版本 `checksum`/`rev` 或 `repo` 被改写（`VersionTampered`）、`sequence` 回退（`RollbackSequence`）。适用于 registry 仓库 CI 门禁（配合 `--pubkey` / `--require-signature`）。
- `plugins.lock.json` 新增可选字段（非空才写，旧 lock 渲染逐字节不变）：`version`（安装版本号）、`registry`（来源索引位置）、`registry_sha256`（安装时索引原始字节 sha256 hex）、`registry_key`（验签命中公钥指纹 hex，未验签为空）、`constraint`（安装的版本约束）。`plugin verify` 保持离线，并比对 `version` 与 manifest 一致（不一致报 `version_mismatch`）。
- 树哈希跨平台一致性修复：clone 与所有二次 `git checkout` 均显式 `-c core.autocrlf=false`（修复非 HEAD rev 在 `autocrlf=true` 机器上二次 checkout 转 CRLF 导致 checksum 漂移）。

**官方插件精选集（v0.13.1 起；已扩展至 30 个，含 20 个纯 Zig 原生插件）**

- `plugins/official/` 共 **30 个**官方插件：
  - 10 个 Node `.mjs` 插件：`github` / `llm` / `rss` / `backup` / `markdown`（安全 HTML 渲染与 lint）/ `crypto`（SHA-256 / HMAC / 编解码）/ `cron`（5 字段解析与 UTC 下次运行）/ `archive`（经 `zilt/fs` 的 store-only ZIP + CRC32）/ `diff`（LCS 统一 diff 与 JSON 结构差异）/ `upload`（经 `zilt/fs` + `zilt/http` 的 HTTPS 分块上传）。
  - 20 个纯 Zig 原生二进制插件（`zig build` 自动编译安装到 `zig-out/plugins/official/<name>/bin/<name>[.exe]`，不依赖 Node 运行时，文件/网络仅经宿主反向代理）：`vault`（Argon2id + XChaCha20-Poly1305 口令加密 KV 保险库）、`s3`（AWS SigV4 与 S3 对象存取）、`webhook`（HTTPS JSON POST）、`compress`（gzip 内存/文件）、`excel`（最小 XLSX 读写）、`notes`（appData Markdown 笔记与全文搜索）、`image-info`（PNG/JPEG/GIF/WebP/BMP 尺寸探测）、`data-convert`（JSON↔CSV/TSV）、`json-schema`（JSON Schema 子集校验）、`template`（占位符模板渲染）、`mime`（MIME 识别与 Content-Type 解析）、`datetime`（UTC 时间解析/格式化/算术）、`semver`（SemVer 2.0 解析/比较/范围/升级）、`dotenv`（.env 解析/序列化）、`text-utils`（文本统计/命名转换/slug/截断）、`path-tools`（跨平台路径规范化/拆分/清洗/安全校验）、`calculator`（算术表达式求值）、`color`（CSS 颜色解析/转换/WCAG 对比度）、`uuid`（UUID v4/v7 生成/校验）、`validate`（邮箱/URL/IPv4/主机名/Luhn/JSON 校验）。
- 每个插件均为最小权限（纯计算插件零权限；涉及文件/网络者显式声明 `appData/**` 与 `https://**`），只用 manifest v2 与 1.0 冻结的反向 RPC（`zilt/fs` / `zilt/http` / `zilt/settings`），源码守卫禁直连 `fetch` / `node:fs` / `node:http(s)` / `node:child_process`（Zig 源码禁 `std.fs` / `std.http` / `std.net`）。
- `scripts/gen-official-index.mjs` 统一生成 `plugins/official/INDEX.json`、权限清单目录 `plugins/official/README.md` 与 30 份插件 README；`--check` 与 `node scripts/test-official-plugins.mjs` 进入 CI 确定性门禁。每插件附 `zilt-plugin.test.json` 负向/契约用例与 mock-host 端到端测试（20 个 Zig 原生插件同时有 `src/core.zig` 纯逻辑单测挂入 `zig build test`）。

### 4.9 沙箱与运行时权限

**沙箱三档**（`Config.plugin_sandbox`，默认 `auto`）：

| 模式 | 语义 |
|---|---|
| `off` | legacy 协作模式（仅 ACL），等同 v0.7 |
| `auto` | 平台尽力而为：资源限制 + **可用则** FS/网络隔离；缺依赖降级并记日志 |
| `strict` | 必须完整隔离；平台能力不足 → 拒绝装载（`SandboxUnavailable`），状态转 `disabled` |

| 平台 | auto 实际手段 | strict |
|---|---|---|
| Windows | **AppContainer**（v0.11.3）：`CreateAppContainerProfile` + `SECURITY_CAPABILITIES`（插件目录 Modify / 解释器目录 RX / 受控环境块，文件与网络由内核拒绝）；Job Object 资源限制仍施加（16 进程 / 512 MiB / 2 GiB） | **通过**（AppContainer） |
| Linux | **bwrap**（实测可用时）：`--die-with-parent --new-session --unshare-pid --unshare-net` + 只读系统目录 + 插件目录读写 + 私有 tmpfs | 不可用则拒绝 |
| macOS | **sandbox-exec**（SBPL）：`deny default` + 只读系统目录/插件目录 + `deny network*` | 不可用则拒绝 |

> **「存在 ≠ 可用」**（v0.8.4）：探测改为真跑一次最小命令（macOS 用生产同款 SBPL 跑 `/usr/bin/true`，
> Linux 用 `bwrap --ro-bind / / --unshare-net true`）。依据：macOS 15.8 runner 的 `sandbox-exec`
> 一带 profile 就 `Abort trap 6`；GitHub Ubuntu runner 的 bwrap 建 netns 后配 loopback 失败。
> 两者都会让插件一 spawn 就死，降级 `cooperative` 才是诚实结果。

**运行时权限**（`Config.plugin_permissions`，默认 `allow`；第三方插件建议 `prompt`）：

| 策略 | 行为 |
|---|---|
| `allow` | manifest scope 命中即放行 |
| `prompt` | 未命中持久化/会话授权 → `pluginEvent{event:"pluginPermissionRequest"}`，**30s 超时按拒绝** |
| `deny` | 只允许已持久化/会话授权 |

`ZILT_PLUGIN_PERMISSIONS=allow|prompt|deny` 覆盖（headless/CI 无 UI 时兜底）；
持久化 `<appData>/plugin-acl.json`；前端 `plugins.permissions.list/grant/revoke/respond`（幂等）。

### 4.10 官方插件

`plugins/official/`（`zig build` 安装到 `zig-out/plugins/official/`，**不自动装载**）：

| 插件 | 能力 | 权限 |
|---|---|---|
| `github` | `searchRepositories` / `getRepository` / `listIssues` | `https://api.github.com/**` |
| `llm` | `chat`（OpenAI 兼容 Chat Completions） | `https://api.openai.com/**` |
| `rss` | `fetchFeed`（RSS 2.0 / Atom） | `https://**` |
| `backup` | `createBackup` / `listBackups`（appData JSON 归档） | `appData/**` |
| `markdown` / `crypto` / `cron` / `diff` | 零权限纯计算（渲染/lint、哈希编解码、cron 解析、diff） | 无 |
| `archive` | `createZip` / `inspectZip`（store-only ZIP 与 CRC32） | `appData/**` |
| `upload` | `planUpload` / `uploadFile` / `status`（HTTPS 分块上传） | `appData/**` + `https://**` |
| `vault` | `create` / `open` / `set` / `get` / `delete` / `keys` / `lock` / `status`（口令加密保险库） | `appData/**` |
| `compress` / `excel` / `notes` / `image-info` | gzip、XLSX 读写、Markdown 笔记与搜索、图片尺寸探测 | `appData/**` |
| `s3` | `signRequest` / `listObjects` / `putObject` / `getObject` / `status`（AWS SigV4 + S3） | `https://**` |
| `webhook` | `postJson` / `status`（HTTPS JSON POST） | `https://**` |
| `data-convert` / `json-schema` / `template` / `mime` / `datetime` / `semver` / `dotenv` / `text-utils` / `path-tools` / `calculator` / `color` / `uuid` / `validate` | 零权限纯计算（格式转换、Schema 校验、模板、MIME、时间、语义版本、.env、文本/路径、计算器、颜色、UUID、格式校验） | 无 |

`vault` 为纯 Zig 原生二进制插件（`plugin-kit` 入口，无 Node 依赖），加密参数 Argon2id（m=19456 KiB, t=2, p=1）+ XChaCha20-Poly1305，提供 `create`/`open`/`set`/`get`/`delete`/`keys`/`lock`/`status` 8 个命令，文件只走 `zilt/fs`（`appData/**` 下 `vaults/` 目录）。
其余 19 个纯 Zig 原生插件同样以 `src/core.zig`（纯逻辑 + 单测）与 `src/main.zig`（`plugin-kit` stdio 入口）分层，`zig build` 统一编译安装；完整 30 个插件清单、命令与平台支持矩阵以 `plugins/official/INDEX.json` 与 `docs/PLUGIN_API.md` 为准。
前 10 个 `.mjs` 插件为无外部依赖的 Node MCP 插件，网络/文件只走 `zilt/http` / `zilt/fs`。
**密钥只从环境变量读**：`GITHUB_TOKEN`、`ZILT_LLM_API_KEY`（可选 `ZILT_LLM_MODEL` / `ZILT_LLM_BASE_URL`）、`ZILT_S3_ACCESS_KEY` / `ZILT_S3_SECRET_KEY` / `ZILT_S3_REGION`（可选 `ZILT_S3_SESSION_TOKEN`）；
自定义 LLM base URL 需同步改 manifest 的 http 权限；`s3` 的 `signRequest` 为纯计算命令（显式传参，不发网络请求）。
`scripts/test-official-plugins.mjs` 用 mock host 对全部 30 个插件做命令面、鉴权头、宿主代理与源码守卫断言。

### 4.11 独立 Zig 包与官方插件 SDK（v0.12.4 起；v0.12.5 扩至六个包）

原宿主内部共享层与纯协议数据库驱动已抽为 `packages/` 下六个独立 Zig 包（各自带 `build.zig.zon` + `fingerprint`，
不依赖桌面壳模块 `zilt`），框架内 `src/zilt/{http_shared,net,ws_std,ws,sqlite_ffi,sql}.zig` 保留薄转发层：

| 包（`build.zig.zon` 依赖名） | 导出模块 | 内容 | 目录 |
|---|---|---|---|
| `zilt_http_shared` | `http_shared` / `net` | HTTP 头/URL 解析、`multipart`/body 构造、进度与分片载荷、底层 socket | `packages/http-shared/` |
| `zilt_ws_std` | `ws_std` / `ws` | WebSocket 连接与收发状态机、帧协议（依赖 `zilt_http_shared`） | `packages/ws-std/` |
| `zilt_sqlite_ffi` | `sqlite_ffi` / `sql` | SQLite `dlopen` 绑定（iOS 走静态链接触发 `loadStatic`）、SQL 类型/结果序列化/驱动 VTable/参数绑定 | `packages/sqlite-ffi/` |
| `zilt_plugin_kit` | `plugin_kit` | `protocol`（MCP stdio 单行 JSON-RPC 编解码/分类）+ `proxy`（`zilt/fs`/`zilt/http`/`zilt/settings` 反向 RPC 参数与结果解码）+ `server`（MCP stdio 服务器框架与宿主事件框架） | `packages/plugin-kit/` |
| `zilt_mysql_driver` | `mysql_driver` | 纯 Zig MySQL 线协议驱动（`dsn`/`auth`/`protocol`/`client`，依赖 `sql` 模块） | `packages/mysql-driver/` |
| `zilt_postgres_driver` | `postgres_driver` | 纯 Zig PostgreSQL 线协议驱动（`dsn`/`auth`/`protocol`/`client`，依赖 `sql` 模块） | `packages/postgres-driver/` |

外部 Zig 工程在 `build.zig.zon` 里 `.path` 指向包目录，并在 `build.zig` 里用模块 import 接入
（模块名即 `http_shared` / `ws_std` / `sqlite_ffi` / `plugin_kit` / `mysql_driver` / `postgres_driver` 等；调用 `sqlite_ffi.candidateNames()` 等 C 接口符号时需给模块 `.link_libc = true`，包自身 `build.zig` 已设好）。
完整消费示例见 `examples/standalone-packages/`（只依赖上述六个包，编译与 6 项单测均不启动桌面壳、不访问网络）。

**SQL 驱动抽象（v0.12.5）**：
- `sql` 模块导出 `Engine`（`.sqlite`/`.mysql`/`.postgresql`）、`DriverVTable`、`DriverSession` 与 `bindSqlLiterals`（方言字面量安全绑定：
  `?` 顺序占位，`postgresql` 方言还支持 `$1..$n` 乱序/复用；跳过引号、标识符、`--` 与嵌套 `/* */` 注释内占位符）。
- 驱动包也可脱离 Zilt 宿主直接用于服务端/工具脚本：`openDriver(alloc, dsn) !sql.DriverSession` → `session.query/execute/begin/commit/rollback/migrate` → `session.close(alloc)`。
- 认证支持：MySQL `mysql_native_password`、`caching_sha2_password` fast auth（AuthSwitchRequest 亦支持）；PG Cleartext、MD5、SCRAM-SHA-256
  （PBKDF2-HMAC-SHA256 4096+ 轮次由服务端 `i=` 指定，校验服务端 `v=` 签名）。其余机制（GSSAPI/SSPI、MySQL sha256_password 等）明确返回 `UnsupportedAuthMethod`。
- 结果映射契约：行集 JSON 为对象数组 `[{"col":v,...}]`，`SqlValue.kind` 为 `text/int/real/nul`。MySQL INT 族映射 int、FLOAT/DOUBLE 映射 real（非有限值回落 text）；
  PG int2/int4/int8/oid 映射 int、`bool`（`t`/`f`）映射 int `1`/`0`、float4/float8 映射 real，`numeric` 与 `bytea` 等保持 text 以免精度/编码损失。
- 迁移（`migrate`）：在单事务（`BEGIN`…`COMMIT`，异常 `ROLLBACK`）内执行全部 `statements` 并记录版本——MySQL 建 `zilt_schema_migrations` 表并
  `REPLACE INTO`（version 为非负整数），PG 同表名 `INSERT … ON CONFLICT (id) DO UPDATE`；SQLite 仍走各端既有 `PRAGMA user_version` 路径。
- 已知边界（刻意不静默降级）：驱动 v1 不封装 TLS/SSLRequest，只建明文 TCP（MySQL 遇到非 TLS 的 `caching_sha2_password` 全量认证返回
  `UnsupportedAuthMethod`；PG `sslmode` 非 `disable` 返回 `UnsupportedTlsMode`）。`window.zilt.sql` 每次操作打开独立连接并在结束后关闭
  （无连接池；需要复用会话的场景可直接在 Zig 侧持有 `DriverSession`）。

**Zig 插件 SDK（`plugin_kit`）**：
- `server.Server.init(.{ .name, .version, .tools, .on_host_event })` + `serveStdio(arena.allocator())` 即可实现 MCP stdio 插件；
  宿主发来 `zilt/host-event` 通知触发 `on_host_event`，回调里用 `host.emitEvent(name, payload_json)` 发出 `zilt/plugin-event`（须在 manifest `provides.events` 内）。
- `HostChannel` 提供 `request` / `fsRead` / `fsWrite` / `http` / `settingsGet` / `settingsSetJson` / `emitEvent`；
  **内存约定**：handler 返回给框架的文本切片必须用 `host.alloc` 分配（框架用同一 allocator 释放），自定义错误消息写入 `host.error_message`。
- 模板 `main` 用 `std.heap.ArenaAllocator` 统一托管会话期内存，进程退出一次性回收。

**官方 TS 插件 SDK（`@zilt/plugin-sdk`）**：位于 `packages/plugin-sdk-ts/`（零运行时依赖，Node ≥ 18.18）：
- `HostClient` / `createHostClient`：类型化 `zilt/fs`（read/readText/write/list/stat）、`zilt/http`（request/get/post）、`zilt/settings`（get/set/all，自动解包 `value`/`values`）反向 RPC；错误抛 `HostRpcError`（`.reason` 为稳定错误名如 `ScopeDenied`/`NotFound`）。
- `servePlugin` / `createPluginServer` / `defineTool` / `mcpResult`：MCP stdio 服务器；`zilt/host-event` 同时分发给 `ctx.host` 订阅者与 `onEvent`，`ctx.emit` 发送 `zilt/plugin-event`。
  **并发契约**：stdin 按行独立派发（不能串成单 Promise 链等待 handler 完成，否则 handler 内 `await` 反向 RPC 的回包行被排在它自己后面形成自死锁）；每次 `write` 原子写整行 JSON。
- `defineManifest` / `buildManifest` / `validateManifest`：manifest 生成与校验（对齐宿主 `plugin_manifest` 严格字段与命名规则）。
- 测试运行器：`runPluginTests` / `createMockHost`（内存 files/settings + `httpRoutes` 或自定义函数）与 CLI `zilt-plugin-test <dir> [--json]`；
  自动加载 `<dir>/zilt-plugin.test.json` 与 `<dir>/zilt-plugin.mock.mjs`，子进程模式下把插件发出的 `zilt/*` 反向请求桥接到 mock 宿主。
- 自带 `types/` TypeScript 声明（`exports` 含 `.` 与 `./test` 子路径），支持 `tsc --strict`（含 `--checkJs` 模板工程）。

**脚手架模板（`zilt plugin new`）**：

```sh
zilt plugin new my-plugin                 # 默认模板（保持原 5 文件不变）
zilt plugin new my-ts-plugin --ts         # TS SDK 模板（package.json/tsconfig/入口/zilt-plugin.test.json/mock/README）
zilt plugin new my-zig-plugin --zig --plugin-kit-path <packages/plugin-kit 目录>  # Zig plugin-kit 模板
```

- `--ts` 与 `--zig` 互斥，且内置 `settings` 工具（反向 `zilt/settings`），不再接受 `--with-settings` / `--with-menu`；`--plugin-kit-path` 仅配 `--zig`（默认 `packages/plugin-kit`，生成时自动换算成相对插件根目录的正斜杠 `.path`）。
- `plugin-kit` 的 Zig 测试包（`zig build test-packages`）独立产出各包测试产物，也挂入 `zig build test`。
  注意 Zig 0.17 模块边界：跨模块 `test { _ = m; }` 不会把独立模块的测试并入根模块测试集，因此每个包模块单独 `b.addTest` 执行。
- 端到端门禁：`node scripts/test-plugin-sdks.mjs`（包测试、独立示例工程、TS SDK 单测、真实 `npm pack` 解包 import 与离线安装、`--ts`/`--zig` 的 check/test/mock-host 反向 RPC/宿主事件回环与 `tsc`；已接入 Linux CI）。脚本会剥离 `NODE_OPTIONS`/`ELECTRON_RUN_AS_NODE` 并通过 `ZILT_NODE` 指定真实 node（规避桌面包装环境变量导致孙子 node 启动崩溃）。

**vendored 工程边界（`zilt init` / `zilt upgrade`）**：
- `zilt init` 会把 `packages/` 一并复制到新工程（跳过 `.zig-cache`/`zig-out`），模板 `build.zig.zon` 自带六个 `.path` 依赖，`build.zig` 通过 `src/tools/package_imports.zig` 的 `addTo` 接线。
- `zilt upgrade` 的 vendored 目录扩为 `src/zilt` / `src/tools` / `packages`（升级前备份，旧工程尚无 `packages/` 时跳过备份缺失目录）。
  `upgrade` 对应用自有 `build.zig` / `build.zig.zon` **默认不动**；唯一例外是旧工程缺少独立包接线（`zilt_plugin_kit` 依赖或 `package_imports` 调用）时，会先备份原文件到 `.zilt-upgrade-backup/`，再最小幂等按 6 个依赖 key 逐个补缺 `.path` 依赖、`"packages"` 打包路径与 `zilt_mod` 上的 `package_imports.addTo(...)` 调用（0.12.4 工程升级到 0.12.5 会自动只补 MySQL/PG 两个依赖）（找不到 `const zilt_mod = b.addModule("zilt"` 锚点时不改写，需按模板手动合并），保证从旧版本升级后 `zig build` 可直接编译。移动端 `mobile_build.zig` 内部同样为 `zm` 模块调用了 `package_imports.addTo`。

### 4.12 Agent 驱动 MCP 工具面（v0.13.2 / v0.13.3）

- 入口：`zilt mcp agent`（挂在 1.0 冻结的顶层 `mcp` 命令下，**不新增顶层 CLI 命令**），经 `src/tools/cli.zig` 透传到 `scripts/agent-mcp.mjs`（Node MCP stdio 服务端；脚本路径可用 `ZILT_AGENT_SCRIPT` 覆盖）。
- 统一输出 schema：`{"ok":true|false,"tool":"...","data":{...}|null,"error":null|{"code":"...","message":"..."}}`，MCP `tools/call` 的 `content[0].text` 即为该 JSON。
- 工程根边界：`ZILT_AGENT_ROOT`（默认 cwd），全部相对路径禁止绝对路径、盘符、UNC、反斜杠、NUL 与 `..` 上跳，并在 `resolveInside` 二次确认不逃逸根；工具级 ACL `ZILT_AGENT_TOOLS`（默认仅 4 个只读工具 `project.templates` / `project.doctor` / `commands.metadata` / `logs`，`*` 展开非虚拟输入工具）。所有调用以单行 JSONL 记入 `<root>/.zilt-agent/audit.jsonl`（`ZILT_AGENT_AUDIT=0` 关闭）。
- 生命周期工具（10 个）：`project.templates`、`project.new`、`ui.add_page`、`ui.add_component`、`project.build`、`project.run`、`project.doctor`、`commands.metadata`（从 `governance.zig` 提取冻结清单）、`logs`、`shot`（Windows 实装，其他平台返回 `NotImplemented`）。
- 虚拟输入工具（10 个，v0.13.3）：`input.connect` / `mouseMove` / `mouseClick` / `mouseDrag` / `keyboardType` / `keyboardKey` / `scroll` / `waitFor` / `assert` / `sequence`。**默认关闭**：必须同时设置 `ZILT_AGENT_VIRTUAL_INPUT=1` 且在 `ZILT_AGENT_TOOLS` 中显式授权（`*` 也不绕过开关）；真实输入仅 Windows 经 CDP `Input.*` / `Input.insertText` / `Runtime.evaluate` / `Page.captureScreenshot` 实装，其他平台返回 `NotImplemented`。`input.sequence` 形成「操作 → 截图 → 断言」闭环，截图落盘在根内 `.zilt-agent/shots/`；CDP 端口/地址由 `ZILT_AGENT_CDP_PORT`（默认 9223）/ `ZILT_AGENT_CDP_URL` 指定。

### 4.13 体验收口：热重载状态与模板图标（v0.13.4）

- **热重载状态保留**：`frontend/dev_state.js` 默认惰性，仅 `?zilt_dev=1`、`window.__ZILT_DEV_STATE__=true` 或已有快照激活；`zig build dev` 自动注入 `ZILT_DEV_STATE=1` 并将 `?zilt_dev=1` 附加到 `ZILT_DEV_URL`。重建后恢复激活 tab、滚动位置、焦点与光标、表单草稿；状态上限 64KB / 100 条 / 单值 4096，非法键拒收。纯逻辑契约见 `src/tools/dev_state.zig`，DOM 桩 E2E 见 `scripts/test-dev-state.mjs`。不改动 `window.zilt` 的 46 项冻结顶层成员。
- **菜单 / 托盘原生与模板图标（Tauri 2.13 对齐）**：`zilt:<name>` 模板图标集共 8 个（`app` / `file` / `folder` / `info` / `warning` / `error` / `help` / `shield`），映射表见 `src/zilt/menu_icons.zig`（Windows `IDI_*`、macOS `NSImageName`、Linux GTK 图标名）。Windows `loadMenuBitmap` 实装系统原生加载；`menu.add`/`menu.set` 支持 `icon` / `template_icon` / `role`，`menu.list` 输出 `icon` / `template_icon`；新增 `menu.show_menu(x, y)` 别名（与 `popup` 等价）。macOS / Linux 仅编译对齐（真机验证暂缓）。

### 4.14 v1.0.x 平台一致性补丁（1.0.1）

- **发布流水线（1.0.1-a / b）**：`scripts/release-assets.mjs` 收集各平台产物、规范命名并生成 `SHA256SUMS.txt` + `release-manifest.json`（`verify` 防篡改）；`scripts/release-signing.mjs` 按 secrets 存在性解析签名/公证状态并生成 Release 说明摘要；tag 流水线 `macos-release` 构建 Universal DMG + MAS pkg（secret-gated Developer ID codesign + notarytool），`linux-test` secret-gated GPG 签 x64 deb/rpm，`release` 聚合全部产物、`--require-signed` 严格门禁。配置与 secrets 表见 [`RELEASE_PIPELINE.md`](RELEASE_PIPELINE.md)。
- **桌面文件关联（1.0.1-c）**：打包期通过 `ZILT_INSTALLER_SCHEME`（默认 `zilt`；Linux 兼容旧 `ZILT_DEB_SCHEME`）与 `ZILT_INSTALLER_EXT`（逗号/分号/空白分隔多扩展名，规范化补 `.`、去重、非法字符忽略）注入：
  - macOS `Info.plist` 写 `CFBundleDocumentTypes`（`CFBundleTypeExtensions` + `LSItemContentTypes` 自定义 UTI `<app_id>.<ext>`）与 `UTExportedTypeDeclarations`；后端 `ZiltAppDelegate` 实现 `application:openFiles:` → `openFiles` 事件 `{files:[绝对路径…]}`；
  - Linux deb/AppDir/rpm 的 `.desktop` 写 `MimeType=x-scheme-handler/<scheme>;application/x-<ext>;` 与 `Exec=<exe> %U`，deb `postinst` 对每个扩展名执行 `xdg-mime default <desktop> application/x-<ext>`；运行时 `deep_link.parseArgs` 把已存在文件路径放进 `deepLink` 事件的 `files`；
  - Windows NSIS `ZILT_INSTALLER_EXT` 同步支持多扩展名注册。
- **macOS 平台一致性 I（1.0.1-d）**：
  - `autostart`：`~/Library/LaunchAgents/<app_id>.plist`（`RunAtLoad=true`，`ProgramArguments=[exe, args…]`；`src/zilt/platform/macos/autostart.zig` 负责路径/渲染/解析，后端 `system_fn .autostart` 实现 query/enable/disable/toggle，与 Linux/Windows 的 `{enabled, command}` 语义一致）；
  - `window_key_bindings`：`NSWindow` 运行时子类 `ZiltWindow` 覆写 `keyDown:` / `performKeyEquivalent:`（未匹配时调用父类实现），按 `window.create({keyBindings})` 匹配并发送 `windowKeyBinding {id}` 事件；`src/zilt/keybinding.zig` 为纯匹配逻辑（修饰符必须完全一致）；
  - `resize_dragging`：主线程 `nextEventMatchingMask` 鼠标跟踪循环按边缘调整 frame（`src/zilt/window_geometry.zig` 纯几何计算，最小 120×80）；
  - `prevent_overflow`：窗口 move/resize 后按 `NSScreen.visibleFrame` 夹回工作区；
  - `hide_on_focus_lost`：`windowDidResignKey` 时 `orderOut:`；
  - `fs_watch`：同一次 kqueue 重扫内按 inode（非 0 且类型相同）把消失+新增配对为 `renamed_old` / `renamed_new`，与 Linux inotify 语义对齐。
- **macOS 平台一致性 II 与 WebView profile（1.0.1-e）**：
  - `tray_attach_window`：`config.tray.attach_window` 非空时 `NSStatusItem` 不挂 `menu`，改给 `button` 装 `trayAttachAction:`——左键 toggle 附着窗口显示/隐藏（`orderOut:` / `makeKeyAndOrderFront:` + activate），右键 `popUpStatusItemMenu:` 弹出同一托盘菜单（`tray_menu` 自持，插件重建菜单后自动刷新）。
  - `window_mask`：`window.create({mask})` 把 PNG 经 `NSImage` → `CGImage` 设为 `CALayer mask`（`CALayer` alpha mask 裁剪 WKWebView layer，窗口 `opaque=false` + 透明背景；尺寸变化时 `windowDidResize` 同步 mask frame）。**边界**：AppKit 无 `SetWindowRgn` 等价 API——渲染裁剪生效，点击命中区仍为窗口矩形。
  - `per_window_proxy`（**未登记，边界**）：`window.create({proxy})` 建独立 `WKWebsiteDataStore`（确定性 UUID = `proxyUuid(proxy)`，profile 隔离），但**代理不生效**——macOS 15 runner 实测 `WKWebsiteDataStore.proxyConfigurations` 仅由 WebKit Swift overlay（`Network.ProxyConfiguration`）暴露，无 ObjC 配置类可构造（`setProxyConfigurations:` selector 存在但 `WKProxyConfiguration` 类不存在）；`applyStoreProxy` 运行时探测失败即记日志返回，不虚报。
  - `data_partition`：`webviews.create({partition})` / `window.create({partition})` 用 `WKWebsiteDataStore dataStoreForIdentifier:`（确定性 UUID v5 风格，`src/zilt/webview_profile.zig`，含 partition 名清洗与 `host:port`/`[::1]:port` 代理解析纯逻辑 + 单测）；无痕优先于分区；`window.zilt.webview.clearStorage({partition})` 删除该分区持久化存储（`removeDataStoreForIdentifier:completionHandler:`，全局 no-op block），否则清默认存储全类型数据（`removeDataOfTypes:modifiedSince:completionHandler:`）。
  - `child_webview`：macOS 实装 `webviews.create/remove/navigate/setBounds/focus/list/eval/reparent/setUserAgent/setBrowserAccelerators`；子 WKWebView 挂主内容视图（左上坐标→AppKit 底左换算，`NSViewMinYMargin` 贴顶）；eval 走 `evaluateJavaScript:completionHandler:` 包装脚本 → `__zilt.macosChildEvalResult` → `webviewEval {rid,id,ok,value|error}`；`windowJson` 增 `child_webviews` 计数；`cdp` 返回 `NotSupported`（与 Linux 同）、浏览器加速键仅记录。
  - **iOS（1.0.1-e）**：`window.create({partition|incognito})` 经 `WKWebsiteDataStore`（`dataStoreForIdentifier:` / `nonPersistentDataStore`）隔离并在 `clearStorage({partition})` 时删除；**Android 未实装**（WebView 数据目录是进程级、无每窗无痕 API），能力清单如实标注 iOS 30 / Android 28。
  - **实现注意**：macOS 的 `dataStoreForIdentifier:` / `proxyConfigurations` / `removeDataStoreForIdentifier:` 均为 macOS 14+ WebKit API（iOS 17+），代码全部运行时探测；`_NSConcreteGlobalBlock` 全局 no-op block 仅用于删除/清理 completion（不读结果，不访问 descriptor）。
- **插件宿主 IPC 强制隔离与拒绝审计（1.0.1-g）**：反向 RPC 仅放行 `zilt/fs` / `zilt/http` / `zilt/settings` / `zilt/cancel`（其它 `zilt/*` 回 `MethodNotFound`）；`zilt/fs` 逐项校验 manifest `permissions.fs` glob（`ScopeDenied`），`zilt/http` 校验完整 URL 命中 `permissions.http` glob（`Blocked`），`zilt/settings` 仅按 manifest `contributes.settings` schema 读写；事件出站仅按 `subscribes` 白名单转发、入站 `zilt/plugin-event` 仅接受 `provides.events`。拒绝结果同时写入插件日志审计（`proxy <fs|http|settings> denied: <ScopeDenied|Blocked|Cancelled|…>` / `reverse RPC denied: MethodNotFound`）。
- **`window.open` 新窗口策略扩展（1.0.1-f，macOS）**：`ZiltUIDelegate` 实现 `webView:createWebViewWithConfiguration:forNavigationAction:windowFeatures:`，按 `config.webview.new_window` 四态处理并发送 `webview.new_window {url, policy, request_id?, is_user_initiated}`：`deny` 拒绝；`external` 经 `NSWorkspace` 打开系统浏览器；`new_window` 由框架自建 Zilt 窗口（`spawnWindowEntry`）；`hook` 立即拒绝并登记挂起请求，`__zilt.webview action=newWindowDecision` 回传后执行 `deny`/`external`/`new_window`（缺省/超时 fail-closed）。**移动端（iOS/Android）本轮未接策略钩子**，保持平台 WebView 默认行为（边界见 §2/§6 与 `ACCEPTANCE_v1.0.1.md`）。
- **跨平台 `zilt shot`（1.0.1-h）**：CLI 环境契约（`ZILT_SHOT_OUT` / `ZILT_SHOT_SETTLE_MS` / `ZILT_SHOT_TIMEOUT_MS`）在 Windows（CDP `Page.captureScreenshot`）、macOS（AppKit `cacheDisplayInRect:toBitmapImageRep:` 快照 + 有界 runloop）、Linux（WebKitGTK 快照 / X11 像素回退）三端一致；Agent MCP `shot` 工具取消 Windows-only 限制；虚拟输入 `input.*` 仍仅 Windows 实装（CDP `Input.*`），其它平台明确返回 `NotImplemented` 并在平台矩阵中文档化。

- **跨平台二进制 IPC 帧化通道与 macOS 更新器补齐（1.0.1-i）**：新增 `src/zilt/binary_frame.zig`（ZBF1 帧：magic/flags/seq/total/chunk_len/chunk/fnv1a32，32 KiB 分帧，`encodeAll`/`decodeFrame` 纯逻辑 + 3 项单测）；runtime 注入 `window.__ziltBinaryFrame`（逐帧校验、按 rid 累积、final 发射既有 `__zilt.sharedBuffer` 事件；旧 `__ziltSharedBufferArrived` 单次 base64 入口保留回退）；macOS / Linux 后端 `post_binary_fn` 切换为帧化发送（macOS 新增 `postBinaryEntry` + `bin_queue` 经主线程 `drain` 逐帧 evaluate，冒烟探针增 `binOk` 断言）；macOS / Linux 能力清单登记 `binary_ipc`（非零拷贝边界见 §2.3）；macOS 更新器增裸二进制差分（`tryPatchUpdateMacos`）与 `auto_restart` / 重启接力 helper（`restartHelperTarget` / `runRestartHelperMacos` / `rollbackStagedMacos`）。

---

## 5. 桌面平台专项

### 5.1 Windows

- **WebView2 四供应模式**：`download`（缺运行时自动下载）/ `embed`（随包）/ `offline`（离线安装包）/
  `skip`（假定已装）；由 `ZILT_WEBVIEW2_MODE` / `ZILT_WEBVIEW2_OFFLINE` / `ZILT_WEBVIEW2_INSTALLER` 控制。
- **能力面**：窗口/多窗口/覆盖式标题栏/窗口形状 mask/每按钮状态/失焦与 Escape 隐藏/窗口级 KeyBindings；
  WebView2 Settings（含 `printToPdf`、加速键与手势开关）；CDP；二进制 IPC（SharedBuffer）；
  `zilt shot`（v0.11.5：CLI 命令行截图，`ZILT_SHOT_OUT` 触发 CDP 截图并落盘 PNG）；
  fs（scope/watch/流式）、SQL、store（DPAPI 可选）、http（WinHTTP：https/wss/代理/multipart/流式/上传进度）、
  SQLite、托盘（含暗色图标）/菜单/快捷键/任务栏徽标/通知/剪贴板/拖放/对话框、自启/深链/单实例（HMAC 密封）、
  更新器（ed25519 + 差分 + 回滚 + 周期检查）、WebDriver。
- **分发**：NSIS / MSI（WiX）/ MSIX / zip / sidecar；ARM64 交叉构建 + CI 原生构建/单测；
  PE 资源改写与 Authenticode 签名。
- **组合渲染**：CompositionController 管线已接通，但受上游 WebView2 运行时限制默认回退 HWND
  （`ZILT_COMP_ENABLE=1` 可启用修复后的真实组合管线验证）。

### 5.2 macOS

- **分发**：`.app` 束 + DMG + `codesign` + 公证（notarize）+ Universal（arm64 + x86_64）+ MAS 变体（§5.3）。
- **能力面**（51 项，见 §2）：窗口/多窗口/窗口状态/透明/覆盖式标题栏/每窗 UA、devtools/下载、
  Keychain 加密 store、vibrancy（NSVisualEffectView）、traffic light、托盘（含 1.0.1-e `tray_attach_window`）/菜单/对话框/剪贴板/通知、
  PDF/打印/下载、媒体权限、深链、单实例（flock）、全局热键、拖放、系统信息/Shell/电源/主题、
  `headless`、更新器、打包、插件宿主；1.0.1-e 增 `window_mask`（CALayer alpha mask 渲染裁剪）、
  `data_partition`、`child_webview`；1.0.1-i 增 `binary_ipc`（帧化 evaluate 通道）。
- **更新器**（ADR v0.5.7）：复用平台无关的 ed25519 核心（**不引入 Sparkle**）；
  `.app` 是目录束且签名覆盖整束 → 需**整束原子替换**：
  `extractZipTree` 解压到临时目录 → `stageAppBundle`（`X.app` → `X.app.zilt-old` → 新束接管 `X.app`，
  失败回滚）→ 重启即生效；更新产物契约为「含 `.app` 树的 zip」。
  v1.0.1-i：裸二进制（非 `.app`）支持差分更新（manifest `patch`：基线 sha 校验 → 补丁 sha256+ed25519
  验签 → `patch.zig` applyPatch → 结果 sha256+ed25519 复核 → `stageBytes`，失败回退全量）；
  **`.app` 束仍走全量**（单文件替换会使整束 codesign/公证失效，文档化边界）；`auto_restart` 与
  Windows/Linux 对齐：暂存成功后分离拉起 `<exe> --zilt-restart <exe>`，helper 等旧实例退出（ppid==1）
  → 拉起新版观察 3s（退出码 5 重试 ≤5 次；非 0 退出回滚 `.app` 束或裸二进制备份后重拉）。
- **v0.10.6 补齐**（原 P0 缺口）：`sql`（系统自带 `libsqlite3.dylib` 动态加载，与 Linux 共用
  `src/zilt/sqlite_ffi.zig`）、`screenshot`（`webview.cdp('Page.captureScreenshot')` 子集，走 AppKit
  `cacheDisplayInRect:toBitmapImageRep:` + `representationUsingType:properties:`——**无 block 回调**）、
  `find_in_page`（runtime JS 的 `window.find`，引擎侧实现，无后端分支）。
- **v0.10.7 补齐**：`webview_eval`（脚本包一层经 `postMessage` 回包，绕开 block ABI）、
  `csp`/security.headers（`NSHTTPURLResponse` headerFields，资产与自定义协议响应统一带）、
  `custom_protocol`（`Config.protocols` → `setURLSchemeHandler:forURLScheme:`；WKURLSchemeTask
  不暴露请求体，body 恒 null，POST 不支持）、`incognito`（`nonPersistentDataStore`）、
  `ipc_stream`（`ctx.channelSend` → `__zilt.channel`，冒烟 `chOk` 断言）；以及窗口命令
  从 15/42 提升到 35/42（7 项无 AppKit 等价，明确返回 false）。
- **仍不登记**（无实现证据，降级 `SystemNotAvailable`）：`window_material`（走 `config.vibrancy`，
  不是同一枚举）、`cdp`（除前述截图子集；子 webview CDP 亦 `NotSupported`）、
  `mcp`/`webdriver`/`real_scheme`/`background_throttling`/`profile_settings`
  （`.per_window_proxy` 见 §2.8：WebKit 仅 Swift overlay 暴露 `proxyConfigurations`，无 ObjC 构造入口，
  故不登记；v1.0.1-d 起 `hide_on_focus_lost`/`window_key_bindings`/`resize_dragging`/`prevent_overflow`/
  `autostart` 已实装并登记；v1.0.1-e 起 `window_mask`/`tray_attach_window`/`per_window_proxy`/
  `child_webview`/`data_partition` 已实装并登记）。
  `fs_watch` 用 kqueue + 目录 diff（v1.0.1-d 起同批 inode 配对补齐 `renamed_old`/`renamed_new`）；`websocket` 用
  `std.http.Client` 的 TLS 流 + `ws.zig` 协议层（`src/zilt/ws_std.zig`，reader/writer 双线程 +
  发送队列，`insecure_tls` 不支持、无分片/压缩）。
- **实现注意**（v0.4.5–v0.4.9 实战结论）：
  1. **手搓 Block ABI 是最大技术风险**——先用 `takeSnapshot` 最小用例在 CI 验证，再铺到 PDF/下载；
  2. **私有 API**（`_inspectable`、透明/材质等 macOSPrivateApi 等价面）默认关，opt-in 显式开启，
     App Store 分发前复核；
  3. **`NSApp runModal` 自带嵌套 runloop**，与手动泵兼容；冒烟模式避免触发对话框（否则阻塞探针）；
  4. **全局快捷键走 Carbon `RegisterEventHotKey`**（唯一无需辅助功能权限的路径，与 Wails 同款），
     `AddGlobalMonitor` 需权限，不做默认。

### 5.3 macOS App Store（MAS）

```bash
# 本地/CI 结构校验（无证书 → 未签名 pkg）
bash scripts/macos/bundle-mas.sh
# 真正提交（注入证书）
ZILT_MAS_APP_IDENTITY="3rd Party Mac Developer Application: …" \
ZILT_MAS_INSTALLER_IDENTITY="3rd Party Mac Developer Installer: …" \
bash scripts/macos/bundle-mas.sh
```

产物（`.zilt-out/macos-mas/`）：`Zilt.app`（Universal）/ `mas-entitlements.plist` /
`package-mas.sh` / `Zilt.pkg`。`Info.plist` 额外写 `ITSAppUsesNonExemptEncryption=false`
（系统 TLS 与 ed25519 更新签名不属非豁免加密；新增自研算法须改 true 并交材料）。

**App Sandbox 能力降级矩阵**：

| 能力 | Developer ID | MAS | 说明 |
|---|---|---|---|
| 窗口/托盘/菜单/通知 | ✅ | ✅ | 进程内 AppKit |
| WKWebView + custom scheme 资产 | ✅ | ✅ | 进程内 scheme handler |
| 出站网络（fetch/ws） | ✅ | ✅ | 需 `network.client` |
| 深链/文件关联 | ✅ | ✅ | Info.plist 声明 |
| fs 读（appData/appCache/appLog） | ✅ | ✅ | 容器内路径自动映射 |
| fs 任意路径读写 | ✅ | ⚠️ 仅用户选择 | `files.user-selected.read-write`；绝对路径 scope 需改为选择器 |
| `shell.openUrl/openPath/reveal` | ✅ | ✅ | reveal 受 TCC 提示 |
| `shell.spawn` | ✅ | ❌ | Sandbox 禁止，无降级路径 |
| 插件（进程外子进程） | ✅ | ❌ | 子进程需同 Team 签名；MAS 变体须关闭 `Config.plugins` |
| 自更新器 | ✅ | ❌ | 必须走 App Store 更新 |
| 本地 HTTP 服务器 | ✅ | ⚠️ | 需 `network.server`，默认关 |
| 全局快捷键 | ✅ | ⚠️ | 受 Accessibility 授权影响 |

**Entitlements**：`app-sandbox`（必需）、`network.client`、`device.camera`、`device.audio-input`、
`files.user-selected.read-write`。MAS **不启用** `cs.allow-jit` / `cs.allow-unsigned-executable-memory`
（WebKit 的 JIT 在 Apple 签名的 WebContent 进程内）；Developer ID 分发继续用 `pack_macos.zig` 生成的
`entitlements.plist`（含 JIT 例外）。

**提交清单**：开发者账号 + App Store Connect 记录（Bundle ID = `app.zilt.desktop`）；两类证书；
版本号与 ASC 一致；截图/描述/隐私政策；出口合规；`xcrun altool --upload-app`；
审核备注需说明 `shell.spawn`/插件/自更新在 MAS 变体不可用。CI 只产出未签名 pkg。

### 5.4 Linux

- **栈**：**GTK4 + WebKitGTK 6.0 默认**；GTK3 + WebKit2GTK 4.1 保留为 `-Dgtk=gtk3` legacy 一周期（D7）。
- **GTK4 能力面**：窗口/多窗口/WebView/IPC/fs/http/ws；剪贴板读（text/html/files/image，GdkClipboard 异步面）；
  截图（GdkTexture 失败时 X11 `XGetImage` 回退）；托盘（自实现 D-Bus SNI + DBusMenu，无宿主 watcher 时降级无图标）；
  菜单栏（GtkPopoverMenuBar + GMenu 动作组 + GtkShortcutController 加速键）；脚本拖出（`gdk_drag_begin`）+
  指针抓取（X11 `XGrabPointer`，Wayland 降级）；按域清 cookie（6.0 无该 API → 全量枚举后按域删）；
  文件对话框（GtkFileDialog + xdg-desktop-portal）。
- **Wayland 全局快捷键双路**：portal（`portal_hotkey`）+ X11 路径；托盘挂窗走 XEmbed/SNI。
- **打包**：deb / rpm（`rpmbuild` 实构建，含桌面项与图标、`%post` 刷新 desktop db）/ AppImage /
  AUR PKGBUILD / Flatpak spec；deb `_gpgorigin` 与 rpm `--addsign` 实签实校；
  **AppImage 自包含 WebKit**（随包 + helper 路径改写，无宿主 WebKit 的容器实测通过）。
- **ARM64**：交叉构建脚本 + CI job（QEMU 跑模拟，耗时较长）。
- **边界**：无 server TLS（D8）；无 GNOME 全局/主菜单样式（仅窗口内 GtkPopoverMenuBar）；
  AppImage 随包 WebKit 的沙箱行为随发行版而异（R-5，E2E 显式探测 `SANDBOX_SUPPORT`/`SANDBOX_ACTIVE`）。
- **v0.11.5**：`zilt shot` CLI 在 Linux 未实装（明确返回 2；WebKitGTK 侧 HiDPI/渲染验证暂缓）；
  `window.zilt.inspector` 为纯运行时 JS，随 `ipc.runtime_js` 注入；Linux 桌面行为未在本轮验证。
- **v0.11.4 多 webview 细粒度（Linux 实现、编译对齐）**：`on_new_window` hook（`decide-policy` 立即 ignore 后由前端 `newWindowDecision` 触发 `spawnPolicyWindow` / `openExternalUrl`，不持策略决策避免 `window.open` 阻塞）；子 webview per-webview UA（WebKitSettings）、`browser_accelerators` 仅记录并如实上报、`reparent` 走 GtkOverlay 重挂 + sink 归属更新、子 webview CDP 返回 `NotSupported`（WebKitGTK 无 CDP 通道）。**真实桌面宿主/真机行为未在本轮验证**（以 CI 编译 + Xvfb 冒烟边界为准）。

---

## 6. 移动端（iOS / Android）

> 状态：iOS / Android 两端能力矩阵对齐（各 25 项）；0.11.0 条码 / NFC 与 0.11.2 真机开发回路已落地。

### 6.1 边界（先看这里）

| 能力 | iOS | Android | 说明 |
|---|---|---|---|
| 窗口 + 系统 WebView | ✅ | ✅ | WKWebView / Android WebView；窗口能力边界见 §2.8 |
| 资产服务 | ✅ `zilt://app/*` | ✅ `https://zilt.app/*` | 无本地端口 |
| IPC / 事件 / capability ACL | ✅ | ✅ | 与桌面同一份 `ipc.runtime_js` |
| 分享 / 触觉 / 通知 / 剪贴板 / 深链 | ✅ | ✅ | 两端对等 |
| 文档/照片选择 | ✅ | ✅（SAF） | 统一异步 `mobile.pick()` |
| 加密 store | ✅ Keychain | ✅ Keystore | 语义统一 |
| 安全区 / 方向 / 生命周期 / 主题事件 | ✅ | ✅ | 事件名两端一致 |
| 受限 fs（app 私有目录） | ✅ | ✅ | 见 §6.5 |
| HTTP | ✅ NSURLSession | ✅ OkHttp | 见 §6.6 |
| SQL（SQLite） | ✅ 系统 SQLite（`-lsqlite3`） | ✅ `SQLiteDatabase` | `window.zilt.sql`；见 §6.4 |
| WebSocket | ✅ `NSURLSessionWebSocketTask`（Swift 桥） | ✅ OkHttp WebSocket | `window.zilt.ws.*` / `wsEvent`；见 §6.4 |
| 消息对话框（异步） | ✅ `UIAlertController` | ✅ `AlertDialog` | `mobile.dialog.message/confirm/ask` → `mobileDialog`；见 §6.4 |
| 条码 / 二维码 | ✅ AVCaptureMetadataOutput | ✅ CameraX + ML Kit（bundled） | `mobile.barcode.scan()`；模拟器/无相机返回 `BarcodeUnavailable` |
| NFC NDEF 读 / 写 | ✅ CoreNFC `NFCNDEFReaderSession` | ✅ `NfcAdapter` reader mode | `mobile.nfc.read()/write()`；无硬件返回 `NfcUnavailable`；iOS 需 NFC entitlement |
| 多窗口 | ✅ UIScene（iPad 可开第二 scene；iPhone 单 scene，`create` 返回 `{id:null}`） | ✅ 多 Activity | 边界与私有桥接风险见 §2.8 / §9 |
| 托盘 / 菜单 / 全局快捷键 | ❌ | ❌ | `NotSupported` |
| 桌面式进程外插件 / headless / MCP / server | ❌ | ❌ | 无子进程/Node；WASM 插件候选 v0.11+；移动端 JS 插件宿主见 §6.9 |
| 应用内更新器 | ❌ | ❌ | 走商店更新 |
| WebDriver 真机自动化 | ❌ | ❌ | XCUITest / UiAutomator 冒烟后续产品化 |
| `dialog`（同步）/ `mobile.dialog`（异步） | 同步 ❌ / 异步 ✅ | 同步 ❌ / 异步 ✅ | 不桥接同步 `dialog_fn`；异步消息/确认/输入走 `mobile.dialog.*`（§6.4 / §6.5） |

### 6.2 目录与构建

```text
src/zilt/platform/ios/backend.zig      iOS 后端（UIKit + WKWebView，单窗口）
src/zilt/platform/android/backend.zig  Android 后端（JNI + WebView，单窗口）
src/mobile_ios_main.zig                导出 zilt_ios_start()（持有应用 Config）
src/mobile_android_main.zig            JNI_OnLoad + nativeXxx 导出
src/tools/mobile_build.zig             模板工程复用的 mobile-*-lib 步骤
templates/mobile/ios/                  Info.plist · main.m · build.sh · project.yml · PrivacyInfo.xcprivacy
                                       · ZiltApp.entitlements
templates/mobile/android/              Gradle + MainActivity/Bridge/StoreCrypto · assetlinks.json
```

静态库构建**不需要 Xcode**（静态归档允许未解析符号，Windows/Linux 也能做编译检查）：

```bash
zig build mobile-ios-lib        # → zig-out/ios/{ios-arm64,ios-sim-arm64,ios-sim-x64}/libzilt.a
zig build mobile-android-lib    # → NDK r27；arm64-v8a + x86_64
```

壳工程与运行（iOS 需 macOS + Xcode；Android 需 SDK + NDK + JDK）：

```bash
zilt mobile init --platform ios -d . -n "My App"
zilt mobile doctor                       # 检查 xcodebuild/xcrun/simctl（--mobile 等价入口）
bash ios/build.sh simulator arm64        # → build/ios-simulator-arm64/ZiltApp.app
xcrun simctl install booted build/ios-simulator-arm64/ZiltApp.app
xcrun simctl launch --console-pty booted app.myapp

zilt mobile init --platform android -d . -n "My App"
zilt mobile build --platform android     # debug APK
adb install -r android/app/build/outputs/apk/debug/app-debug.apk
```

`ios/build.sh` 直接 `clang` 链接 `libzilt.a`，不依赖 `.xcodeproj`；需要 Xcode 调试器时用 `project.yml`（xcodegen）。
`zilt mobile init` **不覆盖已有文件**，重复执行只补缺失项——改了模板要先删生成目录再 init 才会同步。

#### 6.2.1 开发回路（v0.11.2）

```bash
zilt mobile run -p android --dev-url http://127.0.0.1:5173
zilt mobile run -p ios     --dev-url http://<mac>.local:5173
```

| 步骤 | Android | iOS |
|---|---|---|
| 构建 | `gradlew assembleDebug` | `ios/build.sh simulator`（真机需 `--release` + 自行签名） |
| 设备 | `adb devices` 第一台 `device`（或 `--device <serial>`） | `simctl list` 第一台 iPhone（或 `--device <udid>`） |
| 转发 | `adb reverse tcp:<port>` → 设备侧统一 `127.0.0.1` | 不需要（走 `.local` 局域网） |
| 安装 | `adb install -r` | `simctl install` / `devicectl install` |
| 启动 | `am start --es ziltUrl <dev-url>` | `simctl launch … -ZiltDevURL <url>` |
| 日志 | `adb logcat -s Zilt:I` | `… --console` |

要点：
- **热重载由前端 dev server 负责**，框架只把 URL 交给 WebView（`startUrl` / `NSUserDefaults`）。
- Android `app/src/debug/AndroidManifest.xml` 打开明文（release 仍 `usesCleartextTraffic="false"`）；
  iOS `NSAllowsLocalNetworking` 只覆盖本地网络，不启用 `NSAllowsArbitraryLoads`。
- iOS 真机安装要求**已签名产物**：`--release` 出来的 `.app` 未签名，需先用 Xcode/工作流签名，
  再 `--no-build --device <udid>` 安装。
- `--dry-run` 打印完整命令序列，CI 用它做契约断言（不碰设备）。

### 6.3 运行链路

**iOS**：

```text
main.m → zilt_ios_start() → UIApplicationMain
       → ZiltAppDelegate（运行时建类）→ UIWindow + ZiltViewController.viewDidLoad
       → WKWebView(config: userContentController + URLSchemeHandler "zilt")
       → load zilt://app/index.html
上行 window.webkit.messageHandlers.zilt.postMessage({...}) → Zig dispatch（builtin → 应用命令）
下行 evaluateJavaScript("window.__ziltDeliver({...})")
```

两个 iOS 专属坑（0.9.0 实测）：`std.debug.print` 的 stderr **不进 unified log**（关键链路走 `NSLog` 双写，
CI 才能按进程名捞 `[ios] …`）；只给 `NSURLResponse` 的 MIME **不生效**（页面被当纯文本），
必须用 `NSHTTPURLResponse initWithURL:statusCode:HTTPVersion:headerFields:` 显式带 `Content-Type`。

**Android**：

- **NDK libc**：Zig 0.17 不内置 Android libc；`build.zig` 自动探测 `ANDROID_NDK_ROOT` /
  `ANDROID_HOME/ndk/<r27>`，生成 `--libc` 路径文件并链接 `log`。
- **JNI 线程模型**：`JNI_OnLoad` 缓存 `JavaVM`；Java → Zig 回调直接用 env；Zig → Kotlin 用
  `Guard.acquire()`（已附加复用，未附加 attach + detach）；`Bridge` 全局引用在 UI 线程建立
  （native 线程 `FindClass` 会走 bootstrap classloader）。
- **runtime 注入**：优先 `WebViewCompat.addDocumentStartJavaScript`；不支持时由
  `WebViewAssetLoader` 的 PathHandler 在 `index.html` 插 `<script>` 兜底。
- **transport shim**：`window.webkit.messageHandlers.zilt` → `ziltWebView`（WebMessageListener）
  或 `ziltAndroid`（addJavascriptInterface），`ipc.runtime_js` 不改 transport 分支。
- **资产**：`https://zilt.app/*` 由 `WebViewAssetLoader` 服务；`assets/zilt` 由 Gradle `syncWebAssets`
  从 `frontend/dist`（不存在时回退 `frontend/`）复制。
- **返回键**：WebView 历史优先，否则 `finish()` 并通知 Zig。
- **Zig 目标语义坑**：Zig 0.17 的 Android 目标 `os.tag` 仍是 **`.linux`**、`abi == .android`
  （枚举里没有 `.android`）；`platform/mod.zig` 必须按 abi 显式分流，否则会误选 GTK 后端。

### 6.4 统一移动 API

**picker（异步）**：

```js
const r = await window.zilt.mobile.pick({ kind: "document", multiple: true });
// kind: "document" | "image"（iOS UIImagePicker / Android SAF GetContent）
// r.files: [{ name, mime, size, path }]；取消 → { ok:true, cancelled:true, files:[] }
```

- JS 生成 `requestId`，后端立即回 `{ok:true,pending:true,requestId}`；didPick / cancel 后发 `mobilePick`
  事件，runtime 按 id 配对并 resolve。
- 选中文件复制进应用沙盒（Android `filesDir/picked/`，iOS `Documents/<app_id>/picked/`），`path` 是稳定绝对路径。
- `multiple` 在 iOS 仅对 document 生效（照片选择器单选）。

**保存文件 / 选择文件夹（v0.10.9）**：

```js
const s = await window.zilt.mobile.save({
  path: "/data/user/0/<pkg>/files/report.txt", // 应用沙盒内已存在的绝对路径（由 fs / pick 返回）
  suggestedName: "report.txt",                 // Android 生效；iOS 以源文件名为准
  mimeType: "text/plain",
});                                            // → { ok, cancelled, path, uri }

const f = await window.zilt.mobile.pickFolder();
// → { ok, cancelled, path, uri }；Android 为 tree URI 并持久化授权
```

- 两者都复用 `mobilePick` 事件与 `requestId` 配对，载荷额外带 `mode: "save"|"folder"`。
- 单飞：picker / save / pickFolder 任一进行中，第二个调用返回 `PickInProgress`。
- Android 的 `path`/`uri` 是 `content://` URI；iOS 的 `path` 是文件系统路径（文件夹会保持 security-scoped 访问）。

**生物识别（v0.10.9 扩展）**：

```js
const a = await window.zilt.mobile.biometric.available();
// { available, type: "face"|"touch"|"none", deviceCredential }

const r = await window.zilt.mobile.biometric.authenticate("解锁", {
  allowDeviceCredential: true,       // true 时允许回退到设备密码/图案
});
// → { ok:true, requestId } / { ok:false, requestId, error, code }
```

**SQL（v0.12.0）**：

```js
const db = `${appDataPath}/notes.db`;
await window.zilt.sql.execute(db, "CREATE TABLE IF NOT EXISTS notes (id INTEGER PRIMARY KEY, body TEXT)");
const ins = await window.zilt.sql.execute(db, "INSERT INTO notes (body) VALUES (?)", ["hello"]);
// → { changes: 1, last_id: 1 }
const rows = await window.zilt.sql.query(db, "SELECT id, body FROM notes WHERE id = ?", [ins.last_id]);
// → [{ id: 1, body: "hello" }]
await window.zilt.sql.migrate(db, 1, ["ALTER TABLE notes ADD COLUMN pinned INTEGER DEFAULT 0"]);
```

- 两端与桌面共用 `window.zilt.sql` 契约（`src/zilt/sql.zig` + 平台驱动）；`params` 支持原生值或 `{kind}` 标记形态。
- v0.12.5：`query`/`execute`/`migrate` 均可传可选第 4 参 `engine`（`'mysql'` / `'postgresql'`，或 `'sqlite'` 默认）；非 SQLite 时首参 `db` 传 DSN 字符串（如 `postgres://user:pass@host:5432/db`），与桌面走同一 `sql_drivers.zig` 纯 Zig 驱动与返回契约。
- iOS 走系统 SQLite（模板 `-lsqlite3`）；Android 走 `android.database.sqlite.SQLiteDatabase`（参数按类型绑定；错误统一映射 `SqliteFailed`）。
- 路径由调用方传入；仅应用沙盒可写路径可用（越界由 OS 拒绝）。

**WebSocket（v0.12.1）**：

```js
const id = await window.zilt.ws.connect("wss://example.com/socket", { headers: { Authorization: "Bearer …" } });
const off = window.zilt.ws.on(id, (ev) => {
  // ev.kind: open | message | close | error
  // ev.data: 文本或二进制（base64，ev.binary === true）；ev.code 关闭码；ev.err 错误名
});
await window.zilt.ws.send(id, "ping");
await window.zilt.ws.close(id, 1000, "bye");
off();
```

- 两端与桌面共用 `wsEvent` 契约（`id/kind/data/binary/code/err`）；事件只回发起窗口。
- iOS 走 `NSURLSessionWebSocketTask`（Swift `ZiltWebSocketHub`）；Android 走 OkHttp WebSocket（JNI 回调）。
- ACL 复用 `http` scope；`insecure_tls` 不支持（系统信任链）；Android 明文 `ws://` 按 `NetworkSecurityPolicy` 预检，iOS 由 ATS 管理。

**消息对话框（v0.12.2）**：

```js
const m = await window.zilt.mobile.dialog.message("已保存", { title: "提示", okText: "好" });
// → { requestId, ok: true, action: "message", confirmed: true, cancelled: false, value: "", error: null }

const c = await window.zilt.mobile.dialog.confirm("删除？", {
  title: "确认", okText: "删除", cancelText: "取消", destructive: true,
});
// → { requestId, ok: true, action: "confirm", confirmed: true|false, cancelled: false|true, value: "", error: null }

const a = await window.zilt.mobile.dialog.ask("名称", {
  title: "输入", defaultValue: "未命名", placeholder: "名称", required: true, maxLength: 32, trim: true,
});
// → { requestId, ok: true, action: "ask", confirmed: true, cancelled: false, value: "…", error: null }
```

- **不桥接同步 `window.zilt.dialog.*`**（`dialog_fn` 阻塞 UI 线程等主 runloop 会死锁，仍返回 `DialogNotAvailable`）。
- `mobile.dialog.*` 走异步 `requestId` → 原生主线程（iOS `UIAlertController` / Android `AlertDialog`）→
  `mobileDialog` 事件（只回发起窗口）→ Promise resolve；结果统一形状
  `{requestId, ok, action, confirmed, cancelled, value, error}`（`error` 成功为 `null`）。
- 取消：`confirmed:false, cancelled:true, value:""`；失败：`ok:false, error:"<ErrName>"`，Promise 始终 resolve 不悬空。
- `ask` 支持 `defaultValue` / `placeholder` / `required` / `maxLength`（UTF-16 码元计数，对齐 iOS `NSString.length`
  与 Android `LengthFilter`）/ `trim`；`required` 为空时原生保持对话框并提示（iOS 禁用确定按钮；Android 拦截提交并设
  `error`）；`destructive` 映射 iOS destructive 样式 / Android 确定按钮红色。
- 错误码：`MissingRequestId` / `InvalidDialogArgs`（未知 `kind`、空正文+空标题、字段超长、`maxLength` 越界、
  默认值超长）/ `DialogInProgress`（单飞，或当前 VC 正在展示模态）/ `NoDialogHost`（无宿主 Activity / VC）/
  `DialogPresentFailed`（Android 原生展示异常）；`ask` 防御性校验 `InputRequired` / `InputTooLong`。
- 单测：`src/zilt/mobile_dialog.zig`（动作分派 / 参数校验 / UTF-16 长度 / trim-required-maxLength / 结果 JSON）；
  CI 用 `ZILT_DIALOG_AUTO`（iOS）/ `ziltDialogAuto`（Android）按序自动响应，断言 message / confirm（含取消）/
  ask（默认值、输入、取消）/ 参数非法错误。

**原生插件窗口上下文（v0.12.3）**：

```js
const r = await window.zilt.nativePlugins.invoke("demoNative", "echo", { n: 7 });
// 结果经 nativePluginResult 事件回传，只投递到发起调用的 webview；
// r.ctx（由示例插件附带）= { windowId, mainThread, hasViewController|hasActivity, platform }
```

- iOS C ABI：`zilt_native_plugin_register_ex(name, commands_json, invoke_ex, ctx)`；回调
  `invoke_ex(ctx, window, command, args_json, request_id)` 的 `window` 为
  `zilt_native_invoke_ctx { uint32 window_id; int is_main_thread; void *view_controller; }`
  （16 字节 C 布局，`view_controller` 即调用方 `UIViewController*`）。
- Android：`Bridge.NativePlugin.invokeWithContext(ctx, command, argsJson)`；`ctx` 为
  `Bridge.NativePluginContext(windowId, activity, webView, mainThread)`，`toJson()` 输出
  `{windowId, hasActivity, hasWebView, mainThread, platform:"android"}`。
- 主线程派发：iOS 由 WebKit 在主线程回调并如实标记 `is_main_thread`（不做跨线程封送）；
  Android 经 `Handler(Looper.getMainLooper())` 派发（已在主线程则直接调用），CI 断言 `mainThread:true`。
- 路由：两端按 `requestId → window_id`（`src/zilt/mobile_native.zig::RequestWindows`，容量 32）
  把 `nativePluginResult` 只投递到发起 webview，结果回传后释放登记；新建窗口/多窗口并发不串。
- 兼容 shim：iOS 旧 `zilt_native_plugin_register` / 旧 `InvokeFn` 走内部适配（忽略上下文但仍在
  主线程派发）；Android 旧 `NativePlugin.invoke` 仍为抽象方法，新 `invokeWithContext` 默认实现
  委托给它；旧 `Bridge.invokeNativePlugin` 保留并回落到当前 Activity/WebView。
- 错误：`MissingRequestId` / `UnknownPlugin` / `UnknownCommand`（同步校验，与旧行为一致）。
- 单测：`src/zilt/mobile_native.zig`（路由表 add / 覆盖 / remove / 满表 / 边界）+
  `src/zilt/platform/ios/native_plugins.zig`（C 布局 / 新 ABI 上下文 / 旧 ABI 兼容 / 错误路径）；
  CI 断言 iOS `[ios] nativeCtx ok=true legacyOk=true`、Android `[android] nativeCtx ok=true legacyOk=true`。

**事件（两端同名同载荷）**：

| 事件 | 载荷 | 触发 |
|---|---|---|
| `mobileLifecycle` | `{state:"foreground"/"background"/"active"/"inactive"/"destroy"}` | 前后台/激活 |
| `safeAreaChanged` | `{top,right,bottom,left}` | 安全区变化（iOS pt / Android dp） |
| `orientationChanged` | `{orientation:"portrait"/"landscape"}` | 旋转 |
| `themeChanged` | `{appearance:"light"/"dark"}` | 系统明暗（与桌面同载荷） |
| `deepLink` | `{url}` | `zilt://app/...` |
| `mobilePermission` | `{kind,granted}` | 权限请求结果 |
| `mobilePick` | `{requestId,ok,cancelled,files,mode?,path?,uri?}` | pick / save / pickFolder 结果 |
| `mobileDialog` | `{requestId,ok,action,confirmed,cancelled,value,error}` | message / confirm / ask 对话框结果 |

两端都维护 `window.__ziltSafeArea`（页面就绪时写初值，事件到达时更新）。

**加密 store 的统一语义**（两端都不把明文写进 `store.json`）：

| 层 | iOS | Android |
|---|---|---|
| 密钥材料 | Keychain item（service=app_id，account=key） | AndroidKeyStore AES-256-GCM 不可导出密钥 |
| 密文位置 | Keychain（系统托管） | `secrets.json`（`v1:<iv_b64>:<ct_b64>`） |
| store.json | `secret:` 标记 | `secret:` 标记 |
| 失败降级 | 明文落盘 + 日志（与桌面一致） | 同左 |

`store.get` 透明解密；`store.all` 返回明文对象；`store.remove` 同时删密钥材料。
模拟器 ad-hoc 签名无 `application-identifier` entitlement → `SecItemAdd` 返回 `-34018`，
故 iOS CI 的 Keychain 断言降级为 warning，加密路径需真机验证。

### 6.5 受限文件访问、运行时授权与 dialog

**`window.zilt.fs.*`**：移动端 `system_fn` 接 `.fs`，复用 `src/zilt/fs_shared.zig`
（`fs_api` 逃逸检查 + ACL 判定 + 12 个操作），返回 JSON 形状与桌面同构。**scope 刻意收窄**：

| scope | iOS | Android |
|---|---|---|
| `appData` | `Documents/<app_id>/`（与 store.json 同根） | `filesDir/` |
| `appConfig` | `Library/Preferences/<app_id>/` | `<pkg>/shared_prefs/` |
| `appCache` | `Library/Caches/<app_id>/` | `<pkg>/cache/` |
| `temp` | `tmp/<app_id>/` | `<pkg>/cache/tmp/` |

`home`/`desktop`/`documents`/`downloads`/`pictures`/`videos`/`exe` 在移动端**没有路径模型**
（SAF 返回 `content://` URI），一律 `ScopeUnavailable`；用户文件访问走 `mobile.pick` / `mobile.save` /
`mobile.pickFolder`（互补而非重叠）。
`fs.watch` / `fs.readStream` 未实装，返回 `FsWatchNotAvailable` / `FsStreamNotAvailable`（不做假实现）。

**运行时授权（`window.zilt.acl.*`）**：判定委托 `security.scopeAllowedWith`，与 Linux/Windows 逐字同语义
（未启用 ACL → 放行；启用后 `capability.scopes` ∪ 运行时 grants 任一命中即放行）；
落盘 `{appData}/acl.json`（`"<kind>:<pattern>"` 字符串数组，格式与桌面一致）；
**载入失败 → 空表 + fail-closed**；app 私有 scope 免 ACL。

**为什么移动端没有同步 `window.zilt.dialog.*`**：`dialog_fn` 是**同步模态**契约（直接返回 `DialogResponse`），
而 picker / 原生模态回调是**异步**（`requestId` → 事件 → Promise resolve）；在 `dialog_fn` 里阻塞 UI 线程
等主 runloop 会**死锁**。因此不桥接、不登记 `.dialog`：文件/照片选择走 `mobile.pick`，消息/确认/输入对话框
走 v0.12.2 的异步 `mobile.dialog.message / confirm / ask`（`requestId` → `mobileDialog` 事件 → Promise，见 §6.4），
其余同步对话框仍 `DialogNotAvailable`。

### 6.6 HTTP（三端）

`window.zilt.http.*` 在 **macOS / iOS / Android** 三端可用；请求构造与事件载荷走共享模块
`src/zilt/http_shared.zig`（头解析 / multipart / `httpResponse` / `httpChunk` / `httpUploadProgress`），
与 Linux/Windows **逐字段同形**；传输各端自备：

| 端 | 传输 | 线程模型 |
|---|---|---|
| macOS | `std.http.Client`（复用 updater 已验证路径） | Zig 后台线程 → `deliverAsync` 主线程封送 |
| Android | JNI → Kotlin **OkHttp** `enqueue` | OkHttp 回调线程 → `jni.acquire` attach → `evaluateJs`（`main.post`） |
| iOS | `NSURLSession` + delegate（`delegateQueue = mainQueue`） | 回调在主线程，状态表无需加锁 |

**各端边界（差异是刻意的）**：

| 参数 | macOS | Android | iOS |
|---|---|---|---|
| `insecure_tls: true` | ❌ `InsecureTlsUnsupported` | ❌ | ❌ |
| `timeout_ms` | ⚠️ **未强制**（std 仅连接阶段有超时且不暴露） | ✅ `callTimeout` | ✅ `setTimeoutInterval:` |
| `follow_redirects: false` | ✅ | ✅ | ❌ `FollowRedirectsUnsupported`（需 block 回调） |
| `upload_resumable` | ❌ `UploadResumableNotAvailable` | ❌ | ❌ |
| 明文 `http://` | 允许（桌面语义） | 预检 `NetworkSecurityPolicy.isCleartextTrafficPermitted(host)` → 不允许即 `CleartextNotAllowed` | 无运行时查询接口 → ATS 拦截（`NSURLError -1022`）**事后**映射 |
| 代理 | 显式 `req.proxy` + `*_proxy` 环境变量；**不读 macOS 系统代理**（SCDynamicStore/PAC） | OkHttp 默认（系统代理） | NSURLSession 默认 |
| CA / 企业根证书 | `std.http.Client` 自动 rescan 系统钥匙串 → MDM 装到 **System keychain** 的根证书可用（login keychain 的不可用） | 系统信任链 | 系统信任链 + ATS |

`insecure_tls` 一律拒绝而非静默忽略——静默忽略会把「不校验」变成「校验」，自签测试环境会以难排查方式失败。

**明文 http 怎么放开**：平台默认禁止（Android 模板 `usesCleartextTraffic="false"`、iOS 无 ATS 例外）。
**不做全局开关**，按域名放开：Android `res/xml/network_security_config.xml` 的
`<domain-config cleartextTrafficPermitted="true">` + manifest 的 `android:networkSecurityConfig`；
iOS `Info.plist` 的 `NSAppTransportSecurity` → `NSExceptionDomains`。

**Zig ↔ 原生传输层的约定**：`headers` 必须是 `[{"name":…,"value":…}]` **数组**
（Android `Bridge.httpRequest` 用 `optJSONArray`）；写成对象会让整条 JSON 非法
（外层 `[]` + 冒号分隔）→ `error:InvalidJson` / `HttpDispatchFailed`，且用户头会被静默丢弃
（v0.10.5 实跑发现并修正，现由 `/echo` 的 `Content-Type` 往返回归）。

### 6.7 分发

**iOS 包内文件**：`ZiltApp`（clang 链接 `libzilt.a`）、`Info.plist`（含 `CFBundleExecutable`/
`CFBundleIdentifier`/`CFBundleURLTypes`）、`PrivacyInfo.xcprivacy`（App Store 2024-05 起强制）、`PkgInfo`。
框架**不采集任何用户数据**（`NSPrivacyTracking=false`、`NSPrivacyCollectedDataTypes` 为空）；
只声明 Required Reason API：`UserDefaults`（`CA92.1`）、`FileTimestamp`（`C617.1`）。

```bash
zilt mobile build --platform ios --release        # device 产物，未签名
codesign -f -s "Apple Distribution: <Team>" \
  --entitlements ios/ZiltApp.entitlements build/ios-device-arm64/ZiltApp.app
xcrun altool --upload-app -f ZiltApp.ipa -t ios --apiKey … --apiIssuer …
```

上架自检：Bundle ID 与 ASC 一致 / `MinimumOSVersion 15.0`；隐私清单 reason 一致；
深链 scheme 与实际用法一致，Universal Links 另需 `ZiltApp.entitlements`（已含 `applinks:zilt.app`）+
站点 `/.well-known/apple-app-site-association`（**模拟器 ad-hoc 刻意不带受限 entitlements → 需真机验证**）；
文件关联（`CFBundleDocumentTypes`：`public.data` / `public.plain-text`，role=Editor、rank=Alternate，按需裁剪）；
图标（模板未带资源，上架前必补）；出口合规 `ITSAppUsesNonExemptEncryption=false`；TestFlight 先内测。

**Android**：

```bash
zilt mobile build --platform android --release   # AAB（未签名）
# → android/app/build/outputs/bundle/release/app-release.aab
```

Play 自检：`applicationId` 与 Console 一致；`versionCode`/`versionName` 递增（模板固定 1 /
`__APP_VERSION__`）；upload keystore 由 `keytool` 生成并在 `signingConfigs.release` 配置（仓库不存 keystore）；
AAB 内含 `lib/arm64-v8a/libzilt.so` 与 `assets/zilt/index.html`；权限文案（`POST_NOTIFICATIONS`/`CAMERA`/
`RECORD_AUDIO`）按实际用途申报；App Links 需把**发布证书** SHA-256 指纹填入 `android/assetlinks.json`、
部署到 `https://zilt.app/.well-known/assetlinks.json`，再把 manifest 的 `autoVerify` 改 `true`；
文件关联 intent-filter（`file`/`content` + `application/octet-stream`/`text/plain`，按需裁剪 mimeType）；
图标模板是占位，上架前换自适应图标；`targetSdk 35` / `minSdk 26`。

常见失败：找不到 NDK → 设 `ANDROID_NDK_ROOT` 或装 `$ANDROID_HOME/ndk/27.0.12077973`；
Gradle 找不到工程 → 用 `-p android`（`zilt mobile build` 已内置）；资产 404 → 确认 `frontend/index.html`
存在；`__ziltDeliver is not a function` → runtime 未注入（检查 document-start 或 HTML 兜底）；
通知不弹 → Android 13+ 需 `POST_NOTIFICATIONS` 运行时权限。

### 6.8 CI 与冒烟断言

| 平台 | Runner | 步骤 |
|---|---|---|
| iOS | `macos-15` | `mobile-ios-lib`（三 ABI）→ `zilt mobile init` → `ios/build.sh` → 模拟器 install/launch → 日志断言 + 截图 artifact |
| Android | `ubuntu-24.04`（API 35 x86_64 模拟器） | SDK/NDK → `mobile-android-lib` → `gradlew assembleDebug` → emulator 冒烟 → 截图 |

断言线（日志前缀是断言来源）：iOS `didFinishLaunching` / `webview created` / `page loaded` /
`[assets] /index.html -> 200` / `[ios] ipc roundtrip greet=true` / 安全区 / 旋转 / `trait dark=` /
剪贴板 / sysinfo / 分享 / 触觉 / 通知 / ws / dialog（`dialog api=true` / `dialog ok=true`）；Android
`[android] starting` / `runtime injected at document-start` /
`[assets] /index.html -> 200` / `page loaded` / `greet` / `store` / `clipboard` / `sysinfo` / `battery` /
`safe area` / `orientation` / `theme` / `hapticOk` / 深链（`onNewIntent`）。

**HTTP 冒烟探针**（显式 opt-in，默认不触发；生产构建与普通冒烟都不发网络请求）：

| 端 | 触发方式 | 断言 |
|---|---|---|
| macOS | 环境变量 `ZILT_HTTP_PROBE_URL` | `http probe dispatched` + `http ok=true status=200` |
| Android | intent extra `ziltHttpProbeUrl`（`Bridge.httpProbeUrl()` 读取） | 上述两条 + `http cleartext denied=true` |

CI 不依赖外网：两边各起本机 `python3 -m http.server`，Android 用 `adb reverse tcp:8099 tcp:8099`
把设备侧 `localhost` 打到宿主机。Android 探针第二段专门验证明文预检：CI 在组装 APK 前加
`network_security_config.xml`（base 禁明文，只放开 loopback 的 `localhost` 与 `127.0.0.1`——两者是不同
host 字面量，判定按 host 走），于是 `http://zilt-probe-denied.invalid/` 被同步拒绝。
探针会先对自己要用的 URL 做一次运行时 ACL 授权（demo 只声明 `http:http://127.0.0.1:*`，而探针走
`localhost`），顺带覆盖 grant 路径。macOS 探针用 `127.0.0.1`，命中已声明 scope，不需额外授权；
异步结果未回时 smokeLoop 多泵最多 8s 事件（`deliverAsync` 靠主线程 drain）。

---

### 6.9 移动端 JS 插件宿主（v0.10.6 已实施）

> 状态：**已实施并在 Android 模拟器实跑验证**。桌面插件是「进程外 MCP stdio」，
> 移动端**没有子进程**，这条路直接不通；Tauri 的做法是 Rust 插件编译进 app + 官方移动插件集，
> Wails 的做法是任意 Go 包编进 `libwails.so`——Zilt 需要自己的等价物。

**候选对比**

| 方案 | 形态 | 优点 | 代价 |
|---|---|---|---|
| **A. WASM 宿主** | 插件编译成 `.wasm`，宿主内解释执行 | 语言无关、可在 iOS 沙箱运行（解释器不受 JIT 限制）、与桌面 manifest 语义可复用 | **要引入 WASM 运行时**（wasm3 / wasmtime 等），与「零依赖」文化冲突；纯 Zig 手写解释器不现实 |
| **B. 原生静态插件** | Swift/Kotlin/ObjC 代码编译进壳工程 | 能力最全、性能最好 | 每个平台一套工具链与 API，框架无法给出统一插件契约；Tauri 也是靠官方插件集填这个坑 |
| **C. JS 插件宿主** ✅ | 插件是 JS 模块，跑在 WebView 内，经既有 `window.zilt.*` 调能力 | **零新依赖**、复用现有 capability ACL / fs / http / mobile API、前端视角自然；两端一致 | 插件与页面**同一 JS 上下文**（信任边界弱于桌面进程外模型）；纯 JS，重计算不划算 |

**实施形态**：C 先行（`src/zilt/mobile_plugins.zig` + 注入脚本）；A 仍作为后续可选
（若确需语言无关或重计算插件，再决定是否 vendor 运行时——那是**新依赖决策**，不与 C 捆绑）。

#### 6.9.1 清单：独立的窄清单（刻意不复用桌面 manifest）

桌面 `zilt-plugin.json` 的 `platforms` + `entry` 是「每平台一个可执行文件」的进程模型。
为了移动端能通过桌面校验而放宽 `platforms`，等于污染桌面契约——正是 `interface.zig`
双向防漂移契约一直在防的那类漂移。因此移动端用独立文件 `zilt-mobile-plugin.json`，
**字段命名与 ACL scope 语法与桌面保持一致**，便于将来合并：

```json
{ "name": "notes", "version": "0.1.0", "description": "…", "entry": "index.js",
  "provides": { "commands": ["list", "add"], "events": ["changed"] },
  "permissions": { "fs": ["appData/notes/**"], "http": ["https://api.example.com/**"] } }
```

校验（未知字段拒绝，防漂移）：`name` 同桌面正则、`version` 走 `validateSemver`、
`entry` 必须是**插件目录内的相对 `.js`/`.mjs`**（`..`/绝对路径/盘符全部拒绝）、
命令非空且不重复、scope 相对且不含 `..` 段、http scope 必须 `http(s)://` 前缀。
**目录名必须与清单 `name` 一致**——否则前端按 `name` 拼的模块路径会指到别的目录。

#### 6.9.2 装载时机与模块加载

- 目录：`<appData>/plugins/<name>/`（iOS = `Documents/<app_id>/plugins`，Android = `filesDir/plugins`）。
- **启动脚本在 `install()` / `onViewDidLoad` 时生成**，扫描目录 → 校验 → 读各插件 `entry` 源码 →
  注入 `window.__ziltMobilePluginCatalog` + runtime。**启动后再放插件不会被装载**（实跑踩过）。
- 模块以 **Blob URL 动态 import**（`URL.createObjectURL(new Blob([src], {type:'text/javascript'}))`）。
  选它是为了两端都不必改资产路由 / `WebViewAssetLoader` 去服务 appData 里的文件；
  代价是**启动时全量载入内存**（单插件源码上限 512 KiB）且 **entry 必须自包含单文件**
  （Blob URL 下相对 import 无法解析）。
- 坏清单/读不出 entry → 跳过该插件并**写日志**，不影响其他插件（`rejected` / `skipped` 列表）。
  迭代错误也留痕——首版 `it.next(io) catch null` 会把中途报错当成「遍历结束」。

#### 6.9.3 调用面与能力收窄

- 调用面就是既有路由：`window.zilt.invoke("<plugin>.<cmd>", args)`（与桌面 `plugin.method` 同名）。
  runtime 给 `invoke` 挂了一层：命中插件名走插件，否则原样转发。
- 只接受清单声明过的命令与事件名；插件模块若导出未声明的命令，**整个插件拒绝装载**
  （`UndeclaredCommand`），而不是静默忽略。
- 插件事件：`mobilePlugins.emit(name, event, payload)` → 校验 `provides.events` → 转 `pluginEvent`。
- 前端 API：`window.zilt.mobilePlugins.{list,preload,invoke,emit,status,catalogError,catalogRawLen}`。

#### 6.9.4 三个原未定项的决策

| 未定项 | 决策 | 理由 |
|---|---|---|
| 是否强制跑在隔离 iframe | **不强制**（同上下文） | isolation 需要整套密封握手；首片先把能力面收窄做实，隔离留作后续 |
| 分发形态 | **只支持内置/预置**，不支持运行时安装 | 运行时安装涉及商店审核与代码签名策略；且当前是启动时扫描，天然不支持热装 |
| 权限默认档 | **清单声明即权限**，不引入 `prompt` | 移动端插件是随 app 分发的第一方代码，不是桌面那种用户可装的第三方；ACL 仍由 `acl_store` 强制 |

#### 6.9.5 如实记录的边界

- **无进程隔离**：`sandboxMode` 语义不适用，不宣称沙箱（桌面 §4.9 的三档沙箱与移动端无关）。
- 插件能力 = `window.zilt.*` 面（fs/http/store/mobile 等），**没有**桌面插件那种反向 RPC 宿主代理。
- 不支持运行时安装、不支持多文件模块、不支持流式加载。
- 清单是**能力声明**，真正强制在宿主侧 ACL；前端拿到的 `list()` 只是描述符。
- 与原生静态插件（方案 B，`.native_plugins`）的分工：v0.12.3 起原生插件回调拿到调用方窗口
  上下文（iOS `UIViewController` / Android `Activity`，按调用 webview 路由、主线程派发），可在
  正确上下文弹原生 UI / 取材；它仍是随 app 编译的原生代码，不提供统一跨端插件契约（见 §6.4）。

#### 6.9.6 实跑验证（Android 模拟器）

放一个合法插件 + 一个故意非法的清单，启动应用后 logcat：

```
[mobile-plugins] rejected broken: UnknownField
[android] mobilePlugins count=1 names=notes:ping:idle
[android] plugin invoke={"pong":true,"got":{}} err=null
[android] plugin catalog rawLen=1 parseErr=null
```

实跑定位到的两个真问题（均已修）：

1. **注入的是数组字面量，前端却按字符串 `JSON.parse`** → `String(array)` 得到 `"[object Object]"`，
   解析失败后被静默吞成空清单：宿主侧明明装载成功，前端 `count=0`。现在同时接受数组与字符串，
   并把解析错误暴露到 `catalogError()`（不静默）。
2. **启动脚本在 `install()` 时生成**，启动后再往 `files/plugins` 放插件不会被装载——
   CI 与本地验证都必须在 `am start` **之前**写好插件。

CI：`android.yml` 在启动前写入两个插件并断言上述四条（`rejected broken` / `count=1` /
`parseErr=null` / `"pong":true`）。

**附：macOS `websocket` 实施记录（v0.10.6 已落地）**

实现落在平台无关的 `src/zilt/ws_std.zig`（macOS 首个使用者，Linux/Windows 后续可直接复用）：

- **连接 / TLS**：`std.http.Client.connectTcpOptions(.{ ..., .protocol = .tls })` 内部完成握手，
  `stream_reader`/`stream_writer` 即解密流，证书链与 CA 沿用 HTTP 同一路径（macOS 会 rescan 系统钥匙串）；
- **协议层**：复用 `ws.zig` 的 `handshakeRequest` / `acceptKey` / `verifyHandshake` / `encodeFrame` /
  `parseFrame`，不重写 RFC 6455；
- **并发**：reader 线程阻塞读帧（`pending` 缓冲拼帧），writer 线程消费发送队列（空队列 5ms 轮询）；
  reader 退出后由主线程 `reapWs` 做 join（reader 不能自 join）；
- **事件**：`wsEvent {id,kind,data,binary,code,err}`，kind = open / message / close / error，经
  `deliverAsync` 封送；
- **边界**：`insecure_tls` 不支持；无分片续帧、无 permessage-deflate；对端不回应 close 时以进程退出
  收尾（socket 归 `std.http` 所有，本模块拿不到 fd 做 shutdown）。

**端到端验证（本地最小 WS 服务端驱动全路径）——一次跑出 5 个真缺陷，均已修**

`ws_std` 平台无关，所以 Windows/Linux/macOS 都能跑这条用例（明文回环，不需要 TLS）：
覆盖「连接 → 握手写 → 握手读 → `verifyHandshake` → 握手尾帧保留 → open → 收 text →
收 ping（自动 pong）→ close → 对端 close echo → 事件序列 → 资源回收」。

| # | 缺陷 | 后果 | 修法 |
|---|---|---|---|
| 1 | `start()` 里对 `url_copy` / `headers_copy` 用了 `defer free` | **use-after-free**：函数一返回就释放，reader 线程刚开读 → 握手前就报 `InvalidUrl` | 改为所有权限移交线程，失败路径用 `errdefer` |
| 2 | 读握手/读帧用了 `Reader.readSliceShort` | **两端互相等对方写满缓冲区，直接死锁** | 新增 `readAvail`（`readVec`，返回一次可用字节，EOF 记 0） |
| 3 | `pending` 用 `c.alloc` 扩容、用 `page_allocator` 释放 | 分配器混用 → `PageAllocator` 报 `incorrect alignment` | 线程内临时缓冲统一用同一分配器 |
| 4 | 升级后的连接从不归还 `connection_pool.used` | `client.deinit()` 触发 `assert(used.first == null)` 崩溃 | 收尾顺序改为「停 writer → join → `release(conn)` → `client.deinit()`」 |
| 5 | `close` 分支先发 close、`finish()` 又补发一次 | 前端收到**两次** close 事件 | `finish(c, closed_sent)` 由调用点声明是否已发 |

另修一处**并发时序**：`client` / `threaded` 原先由 `defer` 在 `runReader` 返回时销毁，而 writer 线程
可能仍在用它写 socket（悬垂指针）——现在 writer 的 join 排在两者销毁之前。

**destroy 的平台差异**（如实记录）：`destroy` 会 `shutdown(recv)` 唤醒阻塞读再 join。POSIX 上
`shutdown(SHUT_RD)` 能让阻塞 read 立即返回，所以 macOS/Linux 是「可强杀」的；Windows 的 overlapped
recv 不会因 shutdown 完成，该断言在 Windows 上跳过（Windows 桌面的 ws 不走本模块）。

---

## 7. 配置与构建

### 7.1 flavors（配置分档）

**解析顺序**（后者覆盖前者，**RFC 7396 merge-patch** 语义）：

```
project 默认值（src/project.zig）→ zilt.config.json → zilt.<platform>.json
  → zilt.<flavor>.json → --config <file>
```

- `-Dflavor=beta` 等价加载 `zilt.beta.json`；显式声明 `flavors` 表时文件缺失报错。
- `--config` 允许匿名 overlay（CI 一次性构建）。
- **数组整体替换**（不做元素级合并）；`null` 删除键；删除后回落到下一层。
- `flavors` 表支持 `extends`（表模式/文件模式可组合）；唯一性 + 循环检测 + 重复 `app_id` 报错 + semver 校验。

**首版覆盖字段**：`app_name` / `app_id` / `version` / `exe_name` / `icon` / `publisher` /
`update_channel` / `single_instance_key`；后续切片加入 `frontend.dev_url` / `capabilities` /
`security.csp` / `window` 默认值。

**实现方式**：合并引擎 `src/zilt/flavor_merge.zig`（平台无关、可单测）→ `build.zig` 读 overlay 得
`ResolvedFlavor` → `b.addOptions()` 投影到 `build_options`，`src/zilt/identity.zig` 取值，缺省回落
`project.zig`。用 build options 而非生成源码：不污染 `src/`、天然参与缓存指纹。

CLI 只做语法糖：`zilt build --flavor beta --config ci.json` → `zig build -Dflavor=beta -Dconfig=ci.json`；
`zilt info` 增 `flavor` / `app_id` 便于验收断言。

### 7.2 构建步骤

| step | 作用 |
|---|---|
| `zig build run` / `dev` | 运行应用（dev 带前端热重载） |
| `zig build test` / `test-packages` / `e2e` | 全量单测（含独立包测试产物）/ 仅跑 `packages/*` 独立包单测 / 端到端 |
| `zig build frontend` | 构建前端产物（`frontend/dist`） |
| `zig build gen` | 生成绑定/身份/capabilities 等 codegen 产物 |
| `zig build gen-plugin-api` / `check-plugin-api` | 生成 / 校验 [`PLUGIN_API.md`](PLUGIN_API.md) |
| `zig build check-docs` | 校验 README / `docs/ZILT.md` 能力数字与 `interface.zig` 一致（v0.10.13） |
| `zig build check-governance` | 校验 1.0 冻结清单（能力/runtime/CLI/WML/插件 v2）与弃用矩阵窗口/文档、安全归档（v0.11.6） |
| `zig build capabilities` | 生成能力清单（供文档与探测） |
| `zig build bundle` / `pack` | 打包（Windows NSIS/MSI/MSIX/zip、Linux deb/rpm/AppImage/Flatpak、macOS .app/DMG） |
| `zig build mobile-ios-lib` / `mobile-android-lib` | 移动端静态库 / 共享库 |
| `zig build doctor` / `info` / `init` | 环境检查 / 项目信息 / 初始化 |

版本号唯一来源 `src/zilt/version.zig`（`src/project.zig` 再导出，`build.zig` 编译期断言一致）。

### 7.3 CLI

`zilt` 子命令：`version` · `doctor [--json] [--gtk=gtk3|gtk4] [--mobile]` · `info` ·
`build [--flavor X] [--config F]` · `new` · `upgrade` · `icon` · `npm-pack` · `mcp` · `shot` ·
`self-update` · `plugin <new|add|check|list|update|remove|verify|search|info|publish|logs|status|dev|test>` ·
`mobile <init|build|doctor>` · `help`。

`doctor` 检查项：zig 版本、WebView2、makensis/signtool/wix、xcodebuild/codesign、GTK/WebKitGTK
（按 `-Dgtk` 变体）、xvfb-run、xdg-open、mksquashfs、webkitdriver、`frontend_dist`、`app_icon`；
`--json` 输出机器可读结果供 CI 门禁。

`zilt upgrade` 升级已有项目的 vendored 框架源码（应用自有文件不动，旧树自动备份）；
`create-zilt-app` 脚手架支持 vue/react/svelte 与 TS 变体，模板一致性由 `scripts/check-templates.mjs` 门禁。

`zilt shot [app] [-o out.png] [--settle ms] [--timeout ms]`（v0.11.5）：解析应用路径（显式参数 /
`ZILT_SHOT_APP` / 同目录 `zilt-app.exe`），通过 `ZILT_SHOT_OUT` + `ZILT_SHOT_SETTLE_MS` +
`ZILT_SHOT_TIMEOUT_MS` 环境变量启动应用；应用在主导航完成后等待 settle、调用
`Page.captureScreenshot` 写 PNG 并退出；CLI 校验退出码、文件大小、PNG 魔数与 IHDR 宽高后报告
`zilt shot: saved ...`。**当前仅 Windows 实装**；macOS / Linux 真机验证暂缓，CLI 在这两平台明确返回 2。

### 7.4 测试与基准

- `zig build test`：框架 + 工具链全量单测 + `packages/*` 独立包测试产物（`zig build test-packages` 可单独只跑六个独立包（9 个测试模块））；
  本机 D: 盘无 ACL 特权的受限环境下 Windows AppContainer 目录写入测试会因 ACL 未生效失败（CI 正常用户目录下通过）。
- CI 矩阵：Windows / Linux GTK4 / Linux GTK3 legacy / Linux arm64 / macOS / iOS / Android 分 workflow。
- 性能基准：`scripts/bench_headless.py`（启动时间 / `POST /zilt/ipc` 吞吐 / 峰值 RSS）+
  GUI 探针（`ZILT_BENCH=1` → 200 次 invoke 延迟 + 4MB 二进制通道回环）+ 阈值门禁
  （`scripts/bench-gate.mjs` + `perf/gate.json`）。

### 7.5 运行时内省与元素检查器（v0.11.5）

- **命令内省**：`window.zilt.commands.metadata()`（转发 `__zilt.commands.metadata`）返回与 TS
  codegen 同源的命令/事件元数据（参数名、类型、可选、返回类型、事件负载字段）。
- **DevTools 元素检查器**：`window.zilt.inspector`（纯运行时 JS，全平台随 `ipc.runtime_js` 注入，
  Windows 冒烟 `c-inspect` 校验）：
  - `open()` 进入点选模式（悬停高亮 + 标签尺寸提示，点击选择；`Esc` 或 `close()` 退出）；
    `active` 只读布尔；`pick()` 打开并返回下一次点选报告（取消返回 `null`）。
  - `report(target)` 返回结构化报告（不显示 UI）：`tag` / `id` / `classes` / `path`、
    `layout { rect, margin, padding, border, display, position, zIndex, overflow, fontSize, color, backgroundColor }`、
    `source { url, line, column, snippet }`（同源拉取页面源码定位静态起始标签行/列；动态节点
    `line=null` 回退 `snippet`）、`a11y[]` 告警列表。
  - `inspect(target)` 生成报告并显示面板（元素/布局/源码位置/无障碍告警）；面板挂 shadow DOM
    隔离宿主 CSS。
  - 无障碍告警码：`img-alt`、`img-alt-empty`、`control-name`、`link-no-href`、`input-label`、
    `positive-tabindex`、`aria-hidden-focus`、`heading-skip`。

### 7.6 1.0 治理与安全流程（v0.11.6）

| 文档 / 门禁 | 内容 |
|---|---|
| [`docs/GOVERNANCE.md`](GOVERNANCE.md) | 版本策略（1.0 起严格 SemVer）、API 冻结流程、弃用策略（≥2 minor）、安全治理与门禁清单 |
| [`docs/API_FREEZE.md`](API_FREEZE.md) | 1.0 冻结清单：能力枚举 77 / `window.zilt` 顶层 46 / CLI 顶层 14 / WML 6 / 插件 manifest 字段 10 / 反向 RPC 3；冻结语义与变更控制 |
| [`docs/DEPRECATIONS.md`](DEPRECATIONS.md) | 弃用矩阵：DEP-001 manifest 字符串 provides、DEP-002 registry v1 写入、DEP-003 GTK3 legacy；宣告 0.11.6，最早移除 1.2.0（含替代面/迁移提示） |
| [`SECURITY.md`](../SECURITY.md) | 支持版本、私有报告渠道（GitHub Security Advisories）、范围、响应目标、协调披露、GHSA/CVE 流程、安全港 |
| [`docs/security/AUDIT-2026-12.md`](security/AUDIT-2026-12.md) | 内部安全自查与 1.0 差距报告（基线 `35fa6a4`）；关闭 AUD-2026-01/02/03，保留 R-1..R-8；**外部独立审计未执行（R-7）**，明确不冒充外审 |
| [`docs/security/THREAT_MODEL_0.13.md`](security/THREAT_MODEL_0.13.md) | 0.13.x 攻击面（B1–B8）与威胁表（T-01–T-14）、预审整改 PRE-0135-01..03、残余风险 |
| [`docs/security/EVIDENCE_PACK_0.13.md`](security/EVIDENCE_PACK_0.13.md) | 外审准备证据包：范围、产物签名校验清单、能力/官方插件/Agent 权限矩阵、依赖与 SBOM；如实声明未外审 |
| [`docs/security/AUDIT_RUNBOOK_0.13.md`](security/AUDIT_RUNBOOK_0.13.md) | 0.13.6 外审运行手册（启动条件/范围/复现命令/发现受理/归档规范/退出标准）；R-7 仍未执行 |
| `src/zilt/governance.zig` + `zig build check-governance` | 治理事实来源与自动校验：从真实 runtime/CLI 源码提取顶层公开面与冻结清单双向比对；能力枚举、WML、插件字段/RPC 与文档逐项核对；弃用矩阵 ≥2 minor 窗口校验；治理/安全文档关键声明检查 |

**弃用窗口规则**：同 major `removal.minor >= since.minor + 2`；跨 major 最早为下一 major 第二个 minor（`X.2.0`）；
移除必须严格晚于宣告；禁止无替代弃用；安全例外需在安全公告列明迁移路径。`check-governance` 单测含
「删 API 名 / 删弃用条目 / 改短窗口 → 校验失败」负向用例。

---

## 8. 决策记录

> 只保留**结论与理由**；逐版本切片与验收明细见 git 历史与 tag。

| 编号 | 结论 | 理由 |
|---|---|---|
| D1/D6 | macOS 顺延到 v0.4.4+，Linux 发行版兼容独立为 v0.4.3 | 一个版本一个主题；GTK4 默认化会改变发布产物 |
| D2 | H18 WML / H19 浏览器扩展默认不排期 | 弹性位，需要时插队（WML 后来在 v0.6.2 排期，H19 维持探针） |
| D3/D8 | server TLS 定为**文档化「外层反代承担」** | Zig std 无服务端 TLS；引入 OpenSSL/mbedTLS 违反零依赖；headless/server 定位本机/内网桥 |
| D4 | 移动端维持后置（后来成为 v0.9–v0.10 主轴） | 桌面结构缺口优先 |
| D7 | GTK3 **不立即移除**，保留 `-Dgtk=gtk3` 至少一个发行版周期 | Ubuntu 22.04 / Debian 12 / RHEL 9 仍在支持期 |
| D9 | v0.5–v0.7 = 桌面对等 → DX/弹性 → 插件生态 | 三大版本自包含 |
| D10 | macOS 更新器**扩展现有 ed25519 核心**，不引 Sparkle | `.app` 整束原子替换可行；零新依赖 |
| D11/D12 | L1b（GTK4 转默认）移出 v0.5，作 v0.6.1 独立切片 | 默认 GTK3 是当时能力最全的栈；v0.6 的 flavors/codegen 与 GTK 栈无关 |
| D13 | v0.7 = 插件生态 + Windows ARM64 + macOS MAS + H19 探针；插件加载 = **进程外**、分发 = **git-based** | 见 ADR：Zig 无稳定 ABI，进程内加载不可分发 |
| D-0.7.7-1 | lockfile 在项目根 `plugins.lock.json` | 便于多目录/自定义 dir |
| D-0.7.7-2 | registry 签名：配公钥则强制，否则警告 | 不阻塞本地开发 |
| D-0.7.8-1 | manifest schema 用「字符串/对象」联合元素，不加平行字段 | 向后兼容旧字符串写法 |
| D-0.8-1 | 沙箱默认 `auto`，`strict` opt-in，manifest 可 `required` | 不破坏现有插件，作者可要求强隔离 |
| D-0.8-2 | Windows AppContainer 标 experimental，Job Object 先 GA | 稳定后转正 |
| D-0.8-3 | 插件权限默认 `allow`，文档推荐第三方用 `prompt` | 保持 v0.7 行为 |
| D-0.8-4 | 官方插件 = GitHub / LLM / RSS / Backup，全部只用 fs/http | 权限最小化，可 mock host 断言 |
| D-0.8-5 | 移动端不进 v0.8 | 插件平台 2.0 先收口 |
| D-0.9-1 | iOS 生命周期 = 薄 Swift/ObjC launcher + Zig `UIApplicationMain` | 复用 macOS 经验 |
| D-0.9-2 | Xcode 工程：模板 `project.yml`（xcodegen）优先，避免维护 pbxproj | 维护成本 |
| D-0.9-3 | iOS 15.0；Android `minSdk 26` / `targetSdk 35` | 覆盖面与 API 可用性平衡 |
| D-0.9-4 | 移动端插件首版不支持；WASM 插件候选 v0.11+ | 无子进程/Node |
| D-0.9-5 | 移动端首版只支持首窗口 | 多窗口是独立工程 |
| D-0.10-1 | Android JS bridge 用 `WebMessageListener` + `window.webkit` shim，旧 WebView 回退 `addJavascriptInterface` | runtime 不改 transport 分支 |
| D-0.10-2 | Android 资产：Gradle 复制 `frontend/dist` → `assets/zilt` + `WebViewAssetLoader` | 无本地端口 |
| D-0.10-3 | 移动端加密 store：iOS Keychain / Android Keystore，复用 `store_encrypted` 语义 | 前端零分支 |
| D-0.10-4 | 1.0（API 冻结/外审）放在移动端对等之后 | 移动端会新增平台契约 |
| D-0.10-5 | 移动端 `dialog` **不桥接、不登记** | 同步模态 vs 异步 picker，阻塞 UI 线程会死锁 |
| D-0.10-6 | 移动端 `fs` 只暴露 app 私有目录 + temp | SAF 是 `content://` URI，无路径模型 |
| D-0.10-7~10 | HTTP 混合传输：移动端原生 + macOS `std.http.Client`；**排除** `std.http.Client` 上移动端 | 绕过 ATS / `network_security_config` 且 CA 轮换会致旧版断连 |
| D-0.10-8 | 明文 http 不做全局开关，模板给按域名放开示例 + Zig 侧显式判 scheme | 为单个内网接口放开整个 app 的明文是最差解 |
| D-0.10-9 | Zilt 不抽象 pinning；但 Android 传输**必须选 OkHttp** | `CertificatePinner`/拦截器留路，`HttpURLConnection` 需自定义 TrustManager |
| D-0.10-11 | `upload_resumable` 移动端不做，但错误需可区分 + 文档给平台后台传输替代 | 后台挂起/Doze 会让续传语义失真 |
| D-0.10-12 | 新增「已登记但子能力受限」表 | 防漂移契约只到枚举成员，整块能力的子能力缺口无处表达 |
| D-0.10-13 | `insecure_tls` 三端一律拒绝 | 静默忽略会把「不校验」变成「校验」 |
| D-0.10-14 | iOS `follow_redirects:false` 不支持 | 需 block 回调，仓库无 block 调用支持且无法本机验证 ABI |
| D-0.10-15 | 明文预检：Android 精确预检，iOS 事后映射 | 不在 Zig 侧维护第二份允许名单；iOS 无运行时查询接口 |
| D-0.10-16 | 移动端插件用**独立窄清单** `zilt-mobile-plugin.json` | 桌面 manifest 的 `platforms`/`entry` 是进程模型；为移动端放宽它等于污染桌面契约 |
| D-0.10-17 | 移动端插件**不做隔离**、**不支持运行时安装**、**不做权限 prompt** | 首片先把能力面收窄做实；插件随 app 分发属第一方代码；运行时安装涉及商店审核与签名策略 |
| D-0.10-18 | 模块以 **Blob URL 动态 import** 载入 | 两端都不必改资产路由/`WebViewAssetLoader` 去服务 appData；代价是启动时全量载入 + 单文件限制 |
| D-0.6.4 | 安全做**内部自查**，外审为弹性项 | solo 维护，外审需资金/协调 |
| D-0.11.6-1 | 1.0 公开面冻结；追加式变更走 minor 且必须同 PR 登记治理表/文档；删除/改名/破坏语义仅 major | 冻结才能让生态稳定；机器门禁防漏登记 |
| D-0.11.6-2 | 弃用窗口 ≥2 minor（同 major +2；跨 major `X.2.0`），禁止无替代弃用；安全修复可在公告中提前收紧但需迁移路径 | 给下游可预期迁移期，同时保留安全止损能力 |
| D-0.11.6-3 | 外审仍为弹性项（R-7）：归档内部自查报告并显式标注「未外审」，不冒充第三方审计 | 诚实边界；solo 维护无预算/协调条件 |
| D-0.11.6-4 | CVE/披露走 GitHub Security Advisories 私有渠道 + GHSA/CVE + 协调披露，写入根 `SECURITY.md` | 使用平台既有 CNA/公告基础设施，不维护私有邮箱 |

---

## 9. 已知边界（诚实清单）

- **插件代理是协作式边界**（R-8）：只有 OS 沙箱生效时才阻断直接 syscall——Windows 走
  AppContainer（v0.11.3）、Linux `bwrap`、macOS `sandbox-exec`；平台不可用且 `auto` 降级
  `cooperative` 时代理仅为协作式边界，`sandboxMode` 如实上报，不假装「已隔离」。
- **`shell.spawn` 在 MAS 不可用**；MAS 下插件与自更新器同样不可用（§5.3）。
- **macOS 无 WebDriver**（Tauri driver 也不支持 macOS，属平台空白）；macOS 无独立 MCP 登记（经 headless 复用）。
- **移动端不是桌面全能力**：菜单/热键/插件/更新器字段被忽略，相关调用返回 `NotSupported`；
  `dialog` 整体不可用；`fs` 仅 app 私有目录。
- **模拟器 ≠ 真机**：iOS Keychain（ad-hoc 签名 `-34018`）、Universal Links、ATS 行为都需真机验证。
- **iOS 场景激活需要 Swift 封装**：`UISceneSessionActivationRequest` 是 Swift struct，ObjC 侧只有
  私有桥接初始化器。正常构建（`ios/build.sh` 带 `swiftc`）走模板里的 `ZiltScene.swift` 调公开 API；
  若环境缺 `swiftc`，会回落到 `_initWithSession:role:`（功能一致，上架有风险，构建日志会显式警告）。
- **AppImage 随包 WebKit 的沙箱随发行版而异**（R-5）；CI 断言按实际能力取值，不写死。
- **Zig 0.17 的两个目标语义坑**：Android 的 `os.tag` 仍是 `.linux`（按 `abi == .android` 分流）；
  `Io.File.Stat.mode` 已移除（需用 `std.c.chmod`）。
- **主角光环陷阱**：`std.debug.print` 的 stderr 在 iOS 不进 unified log（走 `NSLog` 双写）；
  Android 的 `FindClass` 在 native 线程走 bootstrap classloader（`Bridge` 全局引用须在 UI 线程建）。
- **开发者工具平台边界（v0.11.5）**：`zilt shot` CLI 当前仅 Windows 实装（macOS / Linux 真机验证暂缓，
  这两个平台执行时返回 2）；`window.zilt.inspector` 为纯运行时 JS，全平台随 runtime 注入，
  本轮仅 Windows 冒烟（`c-inspect`）验证；macOS / iOS / Android 未真机验证。
- **文档与清单漂移**是本项目的高发风险：`interface.zig` 的双向契约 + 本文 §2.8 表是两个防线，
  新增实装时必须同时更新两处。

---

## 10. 文档导航

| 文件 | 内容 | 维护方式 |
|---|---|---|
| [`README.md`](../README.md) | 项目门面：定位、平台能力矩阵、快速开始、版本记录 | 手写 |
| [`docs/ZILT.md`](ZILT.md) | 本文件：架构 / 能力矩阵 / 安全 / 插件 / 桌面 / 移动 / 配置 / 决策 | 手写（唯一设计文档） |
| [`docs/PLUGIN_API.md`](PLUGIN_API.md) | 插件 API 精确参考（manifest v2、反向 RPC、权限矩阵、registry v2） | **生成物**：`zig build gen-plugin-api`；`zig build check-plugin-api` 校验，勿手改 |
| [`docs/GOVERNANCE.md`](GOVERNANCE.md) | 版本治理、API 冻结流程、弃用策略、安全治理 | 手写；`check-governance` 校验关键声明 |
| [`docs/API_FREEZE.md`](API_FREEZE.md) | 1.0 冻结清单（能力/runtime/CLI/WML/插件 v2） | 手写；`check-governance` 与源码双向校验 |
| [`docs/DEPRECATIONS.md`](DEPRECATIONS.md) | 弃用矩阵与迁移路径 | 数据源 `governance.zig`；`check-governance` 校验窗口与逐项一致 |
| [`SECURITY.md`](../SECURITY.md) | 安全策略、报告渠道、CVE 流程 | 手写；根目录入口 |
| [`docs/security/AUDIT-2026-12.md`](security/AUDIT-2026-12.md) | 0.11.6 内部安全自查报告（第三方外审未执行） | 手写归档；`check-governance` 校验关键声明 |
| [`docs/security/AUDIT-2026-12-26.md`](security/AUDIT-2026-12-26.md) | 0.13.x 深度安全审计执行与整改报告（非第三方认证；11 项发现全部关闭） | 手写归档；`audit-selfcheck` 校验诚实声明与 R-7 标注 |
| [`docs/RELEASE_1.0_CHECKLIST.md`](RELEASE_1.0_CHECKLIST.md) | 1.0 发布就绪清单（1.0.0 bump 完成；第三方外审/V-1 边界如实披露） | 手写；`audit-selfcheck` 校验 |
| [`docs/ACCEPTANCE_v1.0.md`](ACCEPTANCE_v1.0.md) | 1.0 发布准备验收清单（版本 bump / 全量门禁 / 审计执行 / CI 证据） | 手写；随发布校验回填 |
| [`docs/ACCEPTANCE_v1.0.1.md`](ACCEPTANCE_v1.0.1.md) | v1.0.1 验收清单（1.0.1-a ~ 1.0.1-j 切片；真机验证与第三方外审不纳入） | 手写；随切片实施回填 |
| [`docs/RELEASE_PIPELINE.md`](RELEASE_PIPELINE.md) | v1.0.1 起发布流水线与签名配置（tag 触发的 macOS/Linux/Windows 打包、签名/公证 secrets、manifest/校验和、`--require-signed`） | 手写；与 `.github/workflows/ci.yml` 同步 |
| [`docs/security/THREAT_MODEL_0.13.md`](security/THREAT_MODEL_0.13.md) | 0.13.x 威胁表与残余风险 | 手写；`check-security-evidence` / `audit-selfcheck` 校验 |
| [`docs/security/EVIDENCE_PACK_0.13.md`](security/EVIDENCE_PACK_0.13.md) | 外审准备证据包（签名清单/权限矩阵/SBOM） | 手写；`check-security-evidence` 校验 |
| [`docs/security/AUDIT_RUNBOOK_0.13.md`](security/AUDIT_RUNBOOK_0.13.md) | 0.13.6 外审运行手册（R-7 未执行） | 手写；`audit-selfcheck` 校验 |
| [`docs/RELEASE_1.0_CHECKLIST.md`](RELEASE_1.0_CHECKLIST.md) | 1.0 发布就绪清单（草案，R-7/V-1/G-1 阻塞开放） | 手写；`audit-selfcheck` 防虚假外审声明 |
| [`docs/WML.md`](WML.md) | 声明式 HTML 绑定（`data-zilt-event/window/target-window/openurl/confirm`）语法规格 | 手写；代码注释引用 |
| [`docs/ROADMAP.md`](ROADMAP.md) | 版本规划：v0.10.x 收口项与 v0.11.x 能力切片（含验收口径） | 手写；与差距清单双向映射 |
| [`docs/COMPARISON_TAURI2_WAILS3.md`](COMPARISON_TAURI2_WAILS3.md) | 与 Tauri 2.13 / Wails 3.1 的差距登记（判定 + 落地版本 + 来源） | 手写；对方每个 minor 复核一次 |
| [`LICENSE`](../LICENSE) | MIT 许可（Copyright (c) 2026 WindChenhy） | 不动 |

历史规划、逐切片验收与实施状态不再单独维护——需要追溯时查 git 历史与对应 tag。
