# v0.9–v0.10 设计：移动端 iOS-first → Android 对等

> 制定：2026-12-01。基线：**v0.7.6**（tag `v0.7.6` → `468c511`）。
> 前置：v0.8 = 插件平台 2.0（[DESIGN_v0.7.7-v0.8.md](DESIGN_v0.7.7-v0.8.md)）。
> 用户拍板（2026-12-01）：**v0.9 iOS-first，v0.10 Android + 移动端对等**；移动端之后再做 1.0 治理。
> 对标：**Wails v3 移动端**（iOS WKWebView + UIKit / Android WebView + `WebViewAssetLoader`，
> Go 编译为 `libwails.so`）；**Tauri 2.13**（iOS/Android stable、Android Activity、移动端多窗口、iOS 徽标）。
> 状态：**已实施（v0.10.4，2026-12-05）**；0.9.0–0.9.4 为 iOS 链路，0.10.0–0.10.4 为 Android
> 与移动端对等（含两端统一 picker 异步 API 与 Keychain/Keystore 加密 store）。
> 实施记录见 [MOBILE.md](MOBILE.md) 与 [MOBILE_DISTRIBUTION.md](MOBILE_DISTRIBUTION.md)。

---

## 0. 结论与差距

### 0.1 非移动端剩余项

| 项 | 现状/缺口 | 处置 |
|---|---|---|
| WebView 深度 | 命名 profile 隔离（Tauri 2.13 `profileIdentifier`）、Linux `asset://` 媒体自包含、可访问性、下载管理、PDF 对等 | 中/小工程量；0.9.x/0.10.x 维护切片或 v0.11 |
| H19 WebExtensions | WebView2 上游实验 API，长期弹性位 | 继续不排期 |
| 1.0 治理 | API 冻结、弃用策略、外部审计、文档站、LTS | **移动端之后**（移动端会新增平台契约） |
| GTK3 legacy 移除 | 等发行版 EOL（D7） | 不排期 |
| server TLS | D8 已决定外层反代承担 | 不做 |
| 插件平台 2.0 | v0.8 已排 | 按 v0.7.7–v0.8 设计推进 |
| AI/MCP 增强、i18n | 不是结构缺口；MCP 已领先 | 不单独排期 |

**判断**：没有必须挡在移动端前面的功能。移动端是最后一个“特大”项，v0.9–v0.10 全部投入是合理的。

### 0.2 移动端对标（2026-12-01）

> **修正旧判断**：ROADMAP 曾写“Wails iOS 仅 PoC”。Wails v3 移动文档（2026-11-25 更新）
> 已把 iOS/Android 作为正式移动面，不再是 PoC。

| 框架 | 移动端能力 | 架构 |
|---|---|---|
| Wails v3 | iOS + Android；同一 `main.go` 与前端；bindings/events/dialogs/clipboard/安全区/生命周期/触觉/设备信息/通知/安全存储 | iOS：WKWebView + UIKit，`wails://` scheme；Android：WebView + `WebViewAssetLoader`，Go 编译为 `libwails.so`（NDK） |
| Tauri 2.13 | iOS/Android stable；Android Activity、移动端多窗口、iOS 徽标 | Rust 核心 + Swift/Kotlin 原生接口 |
| Zilt | **无** | 本设计补 |

Wails 的移动边界可直接借鉴：首版只支持首窗口；窗口几何/菜单/托盘是 no-op；保存文件对话框不支持
（写沙盒或走分享）；iOS 需要 macOS + 完整 Xcode，Android 需要 SDK + NDK + JDK。

### 0.3 结论

1. **先 iOS**：`src/zilt/platform/macos/` 已有 WKWebView、`objc.zig` 运行时、`zilt://` scheme、
   Keychain、IPC 主链，复用率最高；CI 已有 macOS runner。
2. **再 Android**：JNI/Kotlin/Gradle 是全新栈，但可在 Windows/Linux 构建，适合在 iOS 主链稳定后独立推进。
3. **不做双平台并行**：两套工具链的风险不应塞进同一个大版本。

---

## 1. 目标与非目标

### 1.1 目标

- v0.9：iOS 可构建、可运行、可分发（模拟器 + 真机/TestFlight），复用同一份前端与命令/事件/ACL 语义。
- v0.10：Android 可构建、可运行、可分发（模拟器 + Play AAB），移动端能力矩阵与 iOS 对齐。
- 桌面三平台零回归；移动端新增能力全部进 `interface.zig` 能力矩阵与 `zilt doctor --mobile`。
- 明确移动端边界，不用“桌面全能力”叙事掩盖差异。

### 1.2 非目标

- 移动端插件（无子进程/Node；WASM 插件后续再议）。
- 移动端 headless/MCP/server、多窗口（首版只支持首窗口）、托盘/菜单/全局快捷键/任务栏。
- 移动端应用内更新器（交给 App Store / Play）。
- 移动端 WebDriver 真机自动化（首版用 XCUITest/UiAutomator 冒烟，后续再产品化）。
- 不在 v0.9/v0.10 做 1.0 API 冻结/外审；不在移动端期间重排桌面核心。

---

## 2. 架构

### 2.1 平台选择层

- `src/zilt/platform/mod.zig` 增加：

```zig
.ios => @import("ios/backend.zig"),
.android => @import("android/backend.zig"),
```

- `interface.zig` 增加 `ios_capabilities` / `android_capabilities`，并新增能力枚举（按 L8 契约，
  每个枚举成员至少出现在一个平台清单里）：
  `mobile`、`share`、`haptics`、`biometrics`、`safe_area`、`orientation`、`mobile_lifecycle`。
- 注意 Zig 的目标 OS 语义：iOS 是 `.ios`（不是 `.macos`）；**Zig 0.17 的 Android 目标
  `os.tag` 仍是 `.linux`、`abi == .android`（枚举里没有 `.android` tag）**。
  平台判定必须 `os.tag == .linux and abi == .android` 显式分流，否则会误选 GTK 后端
  （0.10.0 实测踩坑，已在 `platform/mod.zig` 与 `root.zig` 修正）。
- `build.zig` 增加 `is_ios` / `is_android`；桌面专用 step（bundle/dev/pack 等）在移动目标上
  给出明确原因或排除，不静默产出错误产物。

### 2.2 iOS

**复用面**

- `platform/macos/objc.zig`：`objc_msgSend`、`NSString/NSData/NSJSONSerialization`、运行时建类。
- `platform/macos/keychain.zig`：Security.framework Keychain（`store` 加密）。
- `platform/macos/sysinfo.zig` 中的纯逻辑可复用；设备/屏幕/电池信息按 iOS API 补。
- IPC 主链：`WKScriptMessageHandler("zilt")` 上行 + `evaluateJavaScript("window.__ziltDeliver(...)")` 下行，
  与 macOS 逐字一致；`ipc.runtime_js` 不改。

**新增**

- `src/zilt/platform/ios/backend.zig`：
  - `UIApplicationMain`（由 Zig 调用）+ 运行时创建 `UIApplicationDelegate` / `UIViewController`；
  - `WKWebView` + `WKURLSchemeHandler`（`zilt://app`）+ `WKScriptMessageHandler`；
  - 安全区、键盘、旋转、状态栏、前后台、内存警告；
  - 分享、文档/照片选择、通知、Universal Links、剪贴板、相机/麦克风权限、触觉。
- 构建形态：Zig 编译为 **`libzilt.a`**（`aarch64-ios` + `aarch64-ios-simulator` / `x86_64-ios-simulator`），
  Xcode 工程链接 WebKit/UIKit/Security；app 入口是极薄 Swift/ObjC launcher，调 `zilt_ios_start()`。
- 工程生成：`zilt mobile init --platform ios` 生成 `ios/`（`Info.plist`、launcher、`ZiltApp.xcodeproj`）；
  若 pbxproj 维护成本过高，退化为 `project.yml` + xcodegen（实施前定，见 §9）。
- 交叉编译检查：补 `stubs/ios/*.tbd`（UIKit/WebKit/Foundation/Security/CoreGraphics），
  Windows/Linux 上可做编译检查；真实构建/运行由 macOS CI 与 Xcode 承担。
- 最低版本：iOS 15.0（首版；`setInspectable` 等 16.4+ 能力按可用性降级）。

### 2.3 Android

**新增**

- `src/zilt/platform/android/backend.zig` + `jni.zig`：
  - Zig 编译为 **`libzilt.so`**（NDK；`aarch64-linux-android` / `x86_64-linux-android`）；
  - `JNI_OnLoad` 缓存 `JavaVM`；Kotlin Activity 调 `nativeStart()`，Zig 持有 WebView 全局引用；
  - 上行：Kotlin `@JavascriptInterface` / `WebMessageListener` → `nativePostMessage(json)`；
  - 下行：Zig 通过 Kotlin helper（post 到 UI 线程）调 `evaluateJavascript("window.__ziltDeliver(...)")`。
- **runtime 复用技巧**：注入 JS shim，把 Android bridge 伪装成 macOS 的传输形态：

```js
window.webkit = window.webkit || {};
window.webkit.messageHandlers = window.webkit.messageHandlers || {};
window.webkit.messageHandlers.zilt = {
  postMessage(m) { window.ziltAndroid.postMessage(JSON.stringify(m)); }
};
```

  这样 `ipc.runtime_js` 无需新增 transport 分支；Android 只需提供 `window.ziltAndroid`。
- 资产：Gradle 构建期把 `frontend/dist` 复制到 `app/src/main/assets/zilt`；
  Kotlin `WebViewAssetLoader.Builder().setDomain("zilt.app")` 服务 `https://zilt.app/*`，无本地端口。
- 生命周期/UI：`WindowInsetsCompat` 安全区、`adjustResize` 键盘、旋转、状态栏、暗色模式、
  返回键（WebView 历史优先，否则退出）、前后台事件。
- 系统集成：分享 Intent、SAF 文档选择、通知、运行时权限、Keystore、App Links、剪贴板、触觉、
  设备/网络/电池信息。
- 工程生成：`zilt mobile init --platform android` 生成 `android/`（Gradle Kotlin DSL、`MainActivity.kt`、
  `AndroidManifest.xml`、CMakeLists、bridge）。
- 构建环境：Android SDK + NDK r27 + JDK 17；Windows/Linux/macOS 均可构建。
- 最低版本：minSdk 26（Android 8.0），targetSdk 35；WebView 用系统引擎 + `androidx.webkit` 兜底。

### 2.4 共享 runtime / 资产 / 安全

| 面 | iOS | Android |
|---|---|---|
| JS transport | `window.webkit.messageHandlers.zilt`（与 macOS 同） | 注入 shim → `window.ziltAndroid` |
| 下行 | `evaluateJavaScript` | `evaluateJavascript`（UI 线程） |
| 资产 origin | `zilt://app` | `https://zilt.app` |
| CSP | 按 `zilt://app` 生成 | 按 `https://zilt.app` 生成 |
| ACL/isolation | 复用；自定义 scheme iframe 需实测 | 复用；https origin 下隔离 iframe 需实测 |
| 桌面专用 API | 返回 `NotSupported` / no-op | 同左 |
| 平台探测 | `system.info('os')` 返回 `ios`；新增 `mobile: true` | 返回 `android`；`mobile: true` |

`ipc.runtime_js` 的 server 模式判定 `srvMode` 依赖 `window.webkit`/`window.chrome.webview`；
Android shim 注入后会被判为原生 transport，符合预期；移动端不启用 server 模式。

### 2.5 代码布局（拟）

```text
src/zilt/platform/ios/
  backend.zig        # UIApplicationMain + UIViewController + WKWebView + 事件
  objc_ios.zig       # iOS 专属 ObjC 封装（可复用 macos/objc.zig）
  keychain.zig       # 复用 macos/keychain.zig
src/zilt/platform/android/
  backend.zig        # JNI 生命周期 + WebView 桥 + 事件
  jni.zig            # JavaVM/JNIEnv 缓存、全局引用、UI 线程投递
templates/mobile/ios/     # Xcode 工程模板
templates/mobile/android/ # Gradle 工程模板
stubs/ios/                # 交叉编译 tbd 桩
```

---

## 3. 能力边界（首版）

| 能力 | iOS | Android | 说明 |
|---|---|---|---|
| 单窗口 | ✅ | ✅ | 首版只支持首窗口 |
| 多窗口 | ❌ | ❌ | iPad UIScene / Android Activity Embedding 后续 |
| WebView | ✅ WKWebView | ✅ Android WebView | 系统引擎 |
| 资产服务 | ✅ `zilt://app` | ✅ `https://zilt.app` | 无本地端口 |
| IPC/事件 | ✅ | ✅ | 复用 runtime |
| capability ACL / CSP | ✅ | ✅ | 复用 |
| isolation | ⚠️ 待实测 | ⚠️ 待实测 | 自定义 scheme/iframe 的 secure context 差异 |
| fs | ✅ | ✅ | 映射 app 沙盒/私有目录；桌面 scope 部分 `ScopeUnavailable` |
| store 加密 | ✅ Keychain | ✅ Keystore | |
| http / ws | ✅ | ✅ | 平台网络栈/标准 socket |
| 通知 / 剪贴板 / 深链 / 分享 / 触觉 / 生物识别 | ✅ | ✅ | |
| 对话框 | ⚠️ 消息/选择器可用；保存不支持 | ⚠️ 同左 | 写沙盒或分享 |
| 托盘 / 菜单 / 全局快捷键 / 任务栏 / 窗口几何 | ❌ | ❌ | `NotSupported` / no-op |
| 更新器 | ❌ | ❌ | 商店更新 |
| headless / MCP / server | ❌ | ❌ | 首版不做 |
| 插件 | ❌ | ❌ | 无子进程/Node；WASM 后续 |
| WebDriver | ❌ | ❌ | XCUITest / UiAutomator 冒烟，后续产品化 |
| SQL / fs.watch / 多 WebView / 分区 | ❌ | ❌ | 后续按需求补 |

---

## 4. v0.9 iOS 切片

| 切片 | 交付 | 验收 |
|---|---|---|
| 0.9.0 | iOS 工具链：Zig `aarch64-ios` / simulator 静态库、`stubs/ios`、Xcode 模板、`zilt mobile init --platform ios`、CI 模拟器构建 | 模拟器启动；`zilt://app/index.html` 200；桌面零回归 |
| 0.9.1 | iOS 主链：`UIApplicationMain` + delegate + `UIViewController` + WKWebView + scheme + runtime + IPC | `greet` 往返、DOM 标题、截图；`zig build test` 通过 |
| 0.9.2 | iOS 生命周期/UI：前后台、内存警告、安全区、键盘、旋转、状态栏、暗色模式 | XCUITest/日志探针逐项断言 |
| 0.9.3 | iOS 系统集成：分享、文档/照片选择、本地通知、Universal Links、剪贴板、Keychain、相机/麦克风权限、触觉、网络/电池信息 | 每项能力探针 + 权限拒绝路径 |
| 0.9.4 | iOS 分发：签名/archive/TestFlight、Privacy Manifest、App Store 清单、CI 产物/文档 | `xcodebuild archive` 通过；清单完整；零崩溃 |

---

## 5. v0.10 Android + 对等切片

| 切片 | 交付 | 验收 |
|---|---|---|
| 0.10.0 | Android 工具链：NDK + `libzilt.so` + JNI 桥 + Gradle 模板 + `zilt mobile init --platform android` + CI assembleDebug | APK 构建；模拟器启动；资产 200 |
| 0.10.1 | Android 主链：Activity + WebView + `WebViewAssetLoader` + bridge shim + runtime + IPC | `greet` 往返、DOM、截图 |
| 0.10.2 | Android 生命周期/UI：Insets/安全区、键盘、旋转、状态栏、暗色模式、返回键、前后台 | 模拟器逐项断言 |
| 0.10.3 | Android 系统集成：分享 Intent、SAF、通知、运行时权限、Keystore、App Links、剪贴板、触觉、设备/网络/电池 | 每项能力探针 + 权限拒绝路径 |
| 0.10.4 | Android 分发 + 移动端对等：签名/AAB/Play 清单、CI 模拟器、能力矩阵、文档、`zilt mobile build` | AAB 构建；Play 清单；两端能力矩阵对齐；桌面零回归 |

---

## 6. 工具链与模板

### 6.1 CLI

| 命令 | 行为 |
|---|---|
| `zilt mobile init --platform ios\|android` | 在现有项目生成 `ios/` 或 `android/` 壳工程，并给 `build.zig` 增移动构建 step |
| `zilt mobile build --platform ios\|android [--release]` | 包装 `xcodebuild` / `gradlew`；产物路径打印到 stdout |
| `zilt doctor --mobile` | 检查 Xcode/simctl（iOS）、SDK/NDK/JDK（Android），缺失给出安装提示 |

`zilt mobile init` 不覆盖已有文件；重复执行只补缺失项。

### 6.2 build.zig

新增 step（仅移动目标可用）：

```text
zig build mobile-ios-lib          # libzilt.a（device + simulator）
zig build mobile-android-lib      # libzilt.so（NDK）
```

- iOS：`b.addStaticLibrary`，目标 `aarch64-ios` / `aarch64-ios-simulator` / `x86_64-ios-simulator`；
  不链接框架（由 Xcode 链接）。
- Android：`b.addSharedLibrary`，目标 `aarch64-linux-android` / `x86_64-linux-android`；
  链接 `android` / `log`（按需）。
- 两个 step 只依赖 `src/zilt` + 应用 `main.zig`，不触碰桌面 bundle/pack。

### 6.3 生成物

```text
ios/
  ZiltApp.xcodeproj/…
  ZiltApp/Info.plist
  ZiltApp/main.swift                 # 极薄 launcher：调 zilt_ios_start()
  ZiltApp/ZiltApp-Bridging-Header.h  # 声明 void zilt_ios_start(void)
  ZiltApp/Assets.xcassets
android/
  settings.gradle.kts
  build.gradle.kts
  app/build.gradle.kts
  app/src/main/AndroidManifest.xml
  app/src/main/java/zilt/mobile/{MainActivity,Bridge,StoreCrypto}.kt
  app/src/main/assets/zilt/   # Gradle 构建期从 frontend/dist 复制
```

### 6.4 移动端入口约定

- iOS：`src/main.zig` 在 iOS 目标下导出 `pub export fn zilt_ios_start() void`，内部调用
  `zilt.run(comptime config)`；`main.swift` 只负责调用它。桌面目标不受影响。
- Android：`src/main.zig` 在 Android 目标下导出 JNI 入口（`JNI_OnLoad` + `nativeStart`），
  Kotlin `MainActivity` 加载 `libzilt.so` 并调用。
- 两端的 `Config` 仍是 comptime 值；移动端不新增运行时配置系统。

---

## 7. CI 与验收

### 7.1 CI

| 平台 | Runner | 步骤 |
|---|---|---|
| iOS | `macos-15` | `zig build mobile-ios-lib` → `xcodebuild -sdk iphonesimulator` → `simctl` 启动 → 日志 grep + 截图 artifact |
| Android | `ubuntu-24.04` | Android SDK/NDK → `zig build mobile-android-lib` → `./gradlew assembleDebug` → emulator action 冒烟 → `adb` 截图 |
| 桌面 | 现有三平台 job | `zig build test` + 冒烟 + 打包，零回归 |

- iOS 无证书时只做 simulator 构建 + 未签名 archive；真机/TestFlight 由人工验收。
- Android 无签名时只做 debug APK + 未签名 AAB；Play 内测由人工验收。
- 移动端 E2E 与桌面 CI 分 workflow，避免拖慢现有矩阵。

### 7.2 验收链

1. `zig build test`（桌面三平台）0 失败 0 泄漏；移动目标编译检查通过。
2. iOS 模拟器：资产 200、IPC `greet`、安全区/键盘/旋转/主题探针、分享/通知/Keychain 探针。
3. Android 模拟器：资产 200、IPC `greet`、Insets/键盘/旋转/主题/返回键探针、分享/通知/Keystore 探针。
4. 真机/TestFlight/Play 内测：人工按清单验收，记录设备与系统版本。
5. 文档：MOBILE.md（新增）、README 平台表、ROADMAP、能力矩阵同步。

---

## 8. 风险

| 编号 | 风险 | 缓解 |
|---|---|---|
| R-0.9a | iOS 生命周期归属（Zig `UIApplicationMain` vs Swift shell） | 默认薄 Swift launcher + Zig 生命周期；若不稳定退回 Swift 生命周期，Zig 只提供 ViewController |
| R-0.9b | Xcode 工程生成/签名 | 模板 pbxproj；维护成本过高则 `project.yml` + xcodegen；签名走 secrets/人工 |
| R-0.9c | WKWebView 自定义 scheme/fetch/CSP 差异 | 资产走 scheme 导航；API 走 IPC；CSP 按 origin 生成；实测清单 |
| R-0.9d | 模拟器 ≠ 真机 | CI 只做模拟器；真机/TestFlight 人工验收，文档标注 |
| R-0.10a | JNI 线程/局部引用/UI 线程 | 统一 attach/detach + 全局引用；WebView 操作全部 post 主线程；压测 |
| R-0.10b | Android WebView 碎片化 | minSdk 26；`androidx.webkit`；关键 API 可用性降级 |
| R-0.10c | 资产 origin/CSP 两套 | runtime/security 按平台注入；文档明确 `zilt://app` vs `https://zilt.app` |
| R-0.10d | Gradle/NDK 版本漂移 | 固定 NDK r27/JDK 17；`zilt doctor --mobile` 检查 |
| R-0.9e | 移动端能力边界被误解 | 能力矩阵 + `NotSupported` + 文档首屏声明“首版只支持首窗口/无插件/无 MCP” |
| R-0.10e | 商店审核/隐私 | 0.9.4/0.10.4 专门切片：Privacy Manifest、ATS、权限文案、App Links 校验 |
| R-0.9f | 移动端 CI 成本 | 独立 workflow；只在相关路径变更时触发；保留桌面矩阵 |

---

## 9. 决策与待确认

| 编号 | 事项 | 建议 |
|---|---|---|
| D-0.9-1 | iOS 生命周期归属 | 薄 Swift launcher + Zig `UIApplicationMain`（复用 macOS 经验） |
| D-0.9-2 | Xcode 工程生成 | 模板 pbxproj；若维护成本过高，改 xcodegen `project.yml` |
| D-0.9-3 | 最低版本 | iOS 15.0；Android minSdk 26 / targetSdk 35 |
| D-0.9-4 | 移动端插件 | 首版不支持；WASM 插件作为 v0.11+ 候选 |
| D-0.9-5 | 多窗口 | 首版只支持首窗口；iPad/Android 多窗口后续 |
| D-0.10-1 | Android JS bridge | `WebMessageListener` + `window.webkit` shim；旧 WebView 回退 `addJavascriptInterface` |
| D-0.10-2 | Android 资产 | Gradle 复制 `frontend/dist` 到 assets + `WebViewAssetLoader` |
| D-0.10-3 | 移动端安全存储 | iOS Keychain / Android Keystore；复用 `store_encrypted` 语义 |
| D-0.10-4 | 1.0 时机 | 移动端对等（v0.10.4）之后再做 API 冻结/外审 |

---

## 10. 明确不做（v0.9–v0.10）

- 移动端插件、headless/MCP/server、多窗口、托盘/菜单/全局快捷键/任务栏。
- 应用内更新器（商店更新）；移动端 WebDriver 真机自动化产品化。
- 桌面新功能（除回归/安全修复）；API 冻结/外审。
- 重新设计前端运行时；移动端仍用系统 WebView + 同一份 `ipc.runtime_js`。

---

## 11. 参考

- [ROADMAP.md](ROADMAP.md)
- [DESIGN_v0.7.7-v0.8.md](DESIGN_v0.7.7-v0.8.md)（v0.8 插件平台 2.0）
- [PLUGINS.md](PLUGINS.md)（移动端插件不在首版范围）
- [THREAT_MODEL.md](THREAT_MODEL.md)
- Wails Mobile Overview：https://v3.wails.io/guides/mobile/
- Tauri 2.0 Stable Release（mobile 架构）：https://tauri.app/blog/tauri-20/
- Tauri 2.13.0 Release：https://github.com/tauri-apps/tauri/releases/tag/tauri-v2.13.0
