# 移动端（iOS / Android）

> 状态：**v0.10.4（Android 对等 + 移动端能力矩阵收口，2026-12-05）**。设计见
> [DESIGN_v0.9-v0.10_mobile.md](DESIGN_v0.9-v0.10_mobile.md)。
> 切片进度：0.9.0–0.9.4 ✅（iOS）· **0.10.0 ✅ 工具链** · **0.10.1 ✅ 主链** ·
> **0.10.2 ✅ 生命周期/UI** · **0.10.3 ✅ 系统集成** · **0.10.4 ✅ 分发 + 对等**。
>
> 0.9.0 的模拟器实测（CI 断言 + 截图）：`didFinishLaunching` → `window created 402x874`
> → `webview created` → `loading zilt://app/index.html` → `[assets] /index.html -> 200
> (text/html; charset=utf-8)` → `[assets] /styles.css`、`/app.js` 200 → `ipc invoke greet/add`
> → `page loaded`；截图里 demo 前端的自检表格已渲染（桌面专属项按设计 FAIL/NotSupported）。
> 0.10.x 的 Android 实测：`[android] starting` → `runtime injected at document-start` →
> `[assets] /index.html -> 200` → `page loaded` → 探针 `greet/store/clipboard/sysinfo/
> haptic/notification` 全绿；深链 `zilt://app/cold?from=ci` 走 `onNewIntent`。

## 1. 首版边界（先看这里）

| 能力 | iOS | Android | 说明 |
|---|---|---|---|
| 单窗口 + 系统 WebView | ✅ | ✅ | WKWebView / Android WebView |
| 资产服务 | ✅ `zilt://app/*` | ✅ `https://zilt.app/*` | 无本地端口 |
| IPC / 事件 / capability ACL | ✅ | ✅ | 与桌面同一份 `ipc.runtime_js` |
| 分享 / 触觉 / 通知 / 剪贴板 / 深链 | ✅ | ✅ | 0.10.3 两端对等 |
| 文档/照片选择 | ✅ | ✅（SAF） | 统一异步 `mobile.pick()`（见 §6） |
| 加密 store | ✅ Keychain | ✅ Keystore | 语义统一（见 §7） |
| 安全区 / 方向 / 生命周期 / 主题事件 | ✅ | ✅ | 事件名两端一致（见 §6） |
| 多窗口 / 托盘 / 菜单 / 全局快捷键 | ❌ | ❌ | `NotSupported`（移动端无此概念） |
| 插件 / headless / MCP / server | ❌ | ❌ | 无子进程/Node；WASM 插件候选 v0.11+ |
| 应用内更新器 | ❌ | ❌ | 走 App Store / Play |
| WebDriver 真机自动化 | ❌ | ❌ | XCUITest / UiAutomator 冒烟后续产品化 |

## 2. 目录与构建

```text
src/zilt/platform/ios/backend.zig      iOS 后端（UIKit + WKWebView，单窗口）
src/zilt/platform/android/backend.zig  Android 后端（JNI + WebView，单窗口）
src/mobile_ios_main.zig                导出 zilt_ios_start()（持有应用 Config）
src/mobile_android_main.zig            JNI_OnLoad + nativeXxx 导出
src/tools/mobile_build.zig             模板项目复用的 mobile-*-lib 步骤
templates/mobile/ios/                  iOS 壳工程模板（Info.plist · main.m · build.sh · project.yml）
templates/mobile/android/              Android 壳工程模板（Gradle + MainActivity/Bridge/StoreCrypto）
```

构建静态库（**不需要 Xcode**：静态归档允许未解析符号，Windows/Linux 也能做编译检查）：

```bash
zig build mobile-ios-lib
# → zig-out/ios/ios-arm64/libzilt.a          （真机）
#   zig-out/ios/ios-sim-arm64/libzilt.a      （Apple Silicon 模拟器）
#   zig-out/ios/ios-sim-x64/libzilt.a        （Intel 模拟器）
```

生成壳工程 + 打包（**需要 macOS + Xcode**）：

```bash
./zig-out/bin/zilt mobile init --platform ios -d . -n "My App"
./zig-out/bin/zilt mobile doctor            # 检查 xcodebuild/xcrun/simctl
bash ios/build.sh simulator arm64           # → build/ios-simulator-arm64/ZiltApp.app
xcrun simctl install booted build/ios-simulator-arm64/ZiltApp.app
xcrun simctl launch --console-pty booted app.myapp
```

`ios/build.sh` 直接 `clang` 链接 `libzilt.a`，不依赖 `.xcodeproj`；需要 Xcode 调试器时
用可选的 `ios/project.yml`（xcodegen）生成工程。

## 3. 运行链路

```text
main.m → zilt_ios_start() → UIApplicationMain
        → ZiltAppDelegate（运行时建类）
        → UIWindow + ZiltViewController.viewDidLoad
        → WKWebView(config: userContentController + URLSchemeHandler "zilt")
        → load zilt://app/index.html
        → 页面 window.webkit.messageHandlers.zilt.postMessage({...})  上行
        → Zig 分发（builtin → 应用命令）
        → evaluateJavaScript("window.__ziltDeliver({...})")            下行
```

日志前缀 `[ios]` / `[assets]` 是 CI 的断言来源（见 `.github/workflows/mobile.yml`）。

## 4. CI

独立 workflow `iOS`（macos-15），只在移动相关路径或 tag 时触发：

1. `zig build mobile-ios-lib`（三 ABI）
2. `zilt mobile init` → `ios/build.sh`
3. 模拟器 install/launch，断言 `didFinishLaunching` / `webview created` /
   `page loaded` / `[assets] /index.html -> 200`
4. 截图与运行日志作为 artifact

真机/TestFlight 需签名证书，由人工验收（CI 只做模拟器）。

## 4.1 IPC 往返断言（v0.9.1）

页面加载完成后注入探针（与 macOS 的 `__zilt.macosProbe` 同构）：

```js
greet = await window.zilt.invoke("greet", { name: "ios" });
window.webkit.messageHandlers.zilt.postMessage({ zilt:1, kind:"event",
  name:"__zilt.iosProbe", payload:{ greet: greet.message, title: document.title, href: location.href }});
```

后端收到事件后打 `[ios] ipc roundtrip greet=true` 与 `[ios] dom title=…`，CI 断言这两行——
证明「runtime.js 注入成功 → invoke 到 Zig → Zig 回包 → JS Promise 拿到结果 → 事件再回 Zig」
整条链是通的，不只是单向调用。

## 4.2 生命周期 / 安全区 / 明暗（v0.9.2）

- WebView 现在铺在**安全区**内（`safeAreaInsets` 计算 frame，viewSafeAreaInsetsDidChange 与
  viewWillTransitionToSize 时重排），日志 `[ios] safe area top=… bottom=… left=… right=…`。
- 方向：旋转回调里打 `[ios] rotate to WxH`，启动时打 `[ios] orientation portrait|landscape`。
- 明暗：`traitCollectionDidChange:` 打 `[ios] trait dark=true|false (style=…)`。
- 前后台 / 内存警告：`[ios] lifecycle active|inactive|background|foreground` / `[ios] memory warning`。
- CI：启动后 `xcrun simctl ui <udid> appearance dark`，再抓一段日志断言
  `[ios] trait dark=true`，随后还原 light。

## 4.3 系统集成（v0.9.3）

| 能力 | 状态 | 实现 |
|---|---|---|
| 剪贴板读写 | ✅ | `UIPasteboard`（text），经 `clipboard_read_data_fn` / `clipboard_write_data_fn` |
| 设备/系统信息 | ✅ | `UIDevice` + `UIScreen`；另带电池（level/state）与相机/麦克风授权状态 |
| 分享面板 | ✅ | `__zilt.mobile` `{action:"share", text/url/title}` → `UIActivityViewController`（iPad 带 popover 锚点）|
| 触觉 | ✅ | `__zilt.mobile` `{action:"haptic", kind:"light|medium|heavy"}` → `UIImpactFeedbackGenerator` |
| 本地通知 | ✅ | `__zilt.notification show` → `UNUserNotificationCenter`（授权 + `addNotificationRequest`）|
| 权限探针 | ✅ | `AVCaptureDevice authorizationStatusForMediaType:` 同步查询（vide / soun），随 `system.info` 返回 |
| 深链 | ⚠️ | 两路都实现：运行中 `application:openURL:options:`、冷启动 `UIApplicationLaunchOptionsURLKey` → `deepLink` 事件；包内 `CFBundleURLTypes` 已确认，但 `simctl openurl` 在模拟器上不拉起应用（openurl 返回 0，launchctl 无进程）——真机/XCUITest 验证 |
| 文档/照片选择 | ✅ v0.10.3 | 文档 `UIDocumentPickerViewController`（Import 模式，多选）+ 照片 `UIImagePickerController`；delegate `didPick`/`cancel` → `mobilePick` 事件 |
| Keychain 加密 store | ✅ v0.10.3 | Security.framework 链接期绑定；`store.json` 只落 `secret:`，真实值在 Keychain；`get` 透明解密、`all` 返回明文 |

CI 断言（探针逐项跑一遍）：`[ios] clipboard=zilt-ios`、`[ios] sysinfo iOS <ver>`、
`[ios] battery level=… state=… camera=… mic=…`、`[ios] share ok=true`、
`[ios] haptic ok=true style=medium`、`[ios] notification requested title=Zilt iOS`。

## 4.4 两个 iOS 专属坑（0.9.0 实测）

1. **`std.debug.print` 的 stderr 不进 unified log**：模拟器里 `log show` 只能看到 WebKit
   自己的 os_log。关键链路因此走 `NSLog`（`backend.zig::ilog`：`log.print` + `NSLog` 双写），
   CI 的 `--predicate 'processImagePath CONTAINS "ZiltApp"'` 才捞得到 `[ios] …`。
2. **只给 `NSURLResponse` 的 MIME 在 iOS 上不生效**：截图里页面被当成纯文本渲染（显示
   HTML 源码）。改用 `NSHTTPURLResponse initWithURL:statusCode:HTTPVersion:headerFields:`
   并显式带 `Content-Type` / `Content-Length` 后正常。

## 4.5 分发（v0.9.4）

`zilt mobile build --platform ios [--release]` 包一层 `ios/build.sh`；包内固定包含
`PrivacyInfo.xcprivacy`（Required Reason API 声明见
[MOBILE_DISTRIBUTION.md](MOBILE_DISTRIBUTION.md)）。真机签名 / TestFlight / App Store
提交需证书，按该文档的清单人工执行；CI 只验证模拟器 + 未签名路径 + 深链。

## 5. 已知差异与注意

- **不是桌面全能力**：移动端 `Config` 里的菜单/热键/插件/更新器字段会被忽略，
  相关 `window.zilt.*` 调用返回 `NotSupported`。
- 资产 origin：iOS/macOS 是 `zilt://app`，Android 是 `https://zilt.app`（CSP 按 origin 生成）。
- 首版只支持首窗口：iPad 多场景（UIScene）与 Android 多 Activity 留待后续。
- 模拟器 ≠ 真机：安全区/键盘/旋转的实测清单在 0.9.2 补；Android 用模拟器 + UiAutomator 后续补。
- Zig 0.17 的 Android 目标 `os.tag` 仍是 **`.linux`**、`abi == .android`（没有 `.android` tag）；
  `platform/mod.zig` 必须按 abi 分流，否则会误选 GTK 后端。

## 6. 统一移动 API（v0.10.3）

### 6.1 文档/照片选择（异步）

两端使用同一 API；结果为 Promise：

```js
const r = await window.zilt.mobile.pick({ kind: "document", multiple: true });
// 或 kind: "image"（iOS 用 UIImagePicker；Android 用 SAF GetContent）
if (r.cancelled) { /* 用户取消 */ }
// r.files: [{ name, mime, size, path }]
```

- JS 侧生成 `requestId`，后端立即返回 `{ok:true,pending:true,requestId}`；
  didPick 或 cancel 后发 `mobilePick` 事件，runtime 内按 id 配对并 resolve。
- 选中的文件会被复制到应用沙盒（Android `filesDir/picked/`，iOS `Documents/<app_id>/picked/`），
  `path` 是稳定绝对路径；`multiple` 在 iOS 仅对 document 生效（照片选择器为单选）。
- 取消也返回 `{ok:true,cancelled:true,files:[]}`，不抛错。

### 6.2 移动事件（两端同名同载荷）

| 事件 | 载荷 | 触发 |
|---|---|---|
| `mobileLifecycle` | `{state:"foreground"/"background"/"active"/"inactive"/"destroy"}` | 前后台/激活 |
| `safeAreaChanged` | `{top,right,bottom,left}` | 安全区/刘海变化（iOS pt / Android dp）|
| `orientationChanged` | `{orientation:"portrait"|"landscape"}` | 旋转 |
| `themeChanged` | `{appearance:"light"|"dark"}` | 系统明暗（与桌面同载荷）|
| `deepLink` | `{url}` | `zilt://app/...` / App Links |
| `mobilePermission` | `{kind,granted}` | 权限请求结果 |
| `mobilePick` | `{requestId,ok,cancelled,files}` | picker 结果 |

两端都维护 `window.__ziltSafeArea`（页面就绪时写入初始值，事件到达时更新）。

## 7. 加密 store 的统一语义（v0.10.3）

两端都不会把明文写进 `store.json`：

| 层 | iOS | Android |
|---|---|---|
| 密钥材料 | Keychain item（service=app_id，account=key）| AndroidKeyStore AES-256-GCM 不可导出密钥 |
| 密文位置 | Keychain（系统托管）| `secrets.json`（`v1:<iv_b64>:<ct_b64>`）|
| store.json | `secret:` 标记 | `secret:` 标记 |
| 失败降级 | 明文落盘 + 日志（与桌面一致）| 明文落盘 + 日志（与桌面一致）|

`store.get` 透明解密；`store.all` 返回**明文对象**（不泄漏标记）；`store.remove`
同时删除密钥材料。因此同一份前端代码在 iOS/Android/桌面拿到一致的 store 语义。

> **模拟器限制**：`build.sh` 的 ad-hoc 签名没有 `application-identifier` entitlement，
> `SecItemAdd` 返回 `-34018`（Missing Entitlement）；而给 ad-hoc 签名附加受限
> entitlements 又会被 taskgated 判 `Invalid Signature` 拒绝启动。因此 iOS CI 的
> Keychain 断言降级为 warning（与深链同策略），`store` 统一语义仍为硬门禁；
> 加密路径需真机或 Xcode 团队签名验证（失败时按上表文档化降级明文）。

## 8. Android 工程（v0.10.0–0.10.4）

```text
src/zilt/platform/android/backend.zig   JNI 生命周期 + WebView 桥 + 系统集成
src/zilt/platform/android/jni.zig       JavaVM/JNIEnv 缓存、线程 attach、函数表
src/mobile_android_main.zig             JNI_OnLoad + nativeXxx 导出
templates/mobile/android/               zilt mobile init 产物
  settings.gradle.kts · build.gradle.kts · gradlew(.bat)
  app/src/main/java/zilt/mobile/{MainActivity,Bridge,StoreCrypto}.kt
  app/src/main/assets/zilt/             Gradle 构建期从前端 dist 同步
```

构建/运行：

```bash
zig build mobile-android-lib                    # arm64-v8a + x86_64（需 NDK r27）
zilt mobile init --platform android -d . -n "My App"
zilt mobile build --platform android            # → android/app/build/outputs/apk/debug/app-debug.apk
adb install -r android/app/build/outputs/apk/debug/app-debug.apk
```

关键实现：

- **NDK libc 配置**：Zig 0.17 不内置 Android libc；`build.zig` 自动探测
  `ANDROID_NDK_ROOT`/`ANDROID_HOME/ndk/<r27>`，生成 `--libc` 路径文件并链接 `log`。
- **JNI 线程模型**：`JNI_OnLoad` 缓存 JavaVM；Java 回调直接用 env；Zig 主动调 Kotlin
  用 `Guard.acquire()`（已附加复用，未附加 attach + detach）。`Bridge` 类全局引用在
  UI 线程建立（native 线程 FindClass 会走 bootstrap classloader）。
- **runtime 注入**：优先 `WebViewCompat.addDocumentStartJavaScript`；不支持时
  `WebViewAssetLoader` 的 PathHandler 在 `index.html` 里插入 `<script>` 兜底。
- **传输 shim**：`window.webkit.messageHandlers.zilt` → `ziltWebView`（WebMessageListener）
  或 `ziltAndroid`（addJavascriptInterface）；`ipc.runtime_js` 不改 transport 分支。
- **资产**：`https://zilt.app/*` 由 WebViewAssetLoader 服务，`assets/zilt` 是 Gradle
  `syncWebAssets` 从 `frontend/dist`（不存在时回退 `frontend/`）复制。
- **系统集成**：分享 Intent、SAF、通知（channel + POST_NOTIFICATIONS）、运行时权限、
  Keystore、App Links、剪贴板、触觉、电池/网络/设备信息。
- **返回键**：WebView 历史优先，否则 `finish()` 并通知 Zig。

CI：独立 workflow `Android`（ubuntu-24.04，API 35 x86_64 模拟器），断言
`[android] starting` / `[assets] /index.html -> 200` / `greet` / `store` / `clipboard` /
`sysinfo` / `battery` / `safe area` / `orientation` / `theme` / `hapticOk` / 深链。
