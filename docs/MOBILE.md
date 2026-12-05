# 移动端（iOS / Android）

> 状态：**v0.9.0（iOS 工具链 + 首窗口主链，2026-12-04 发布）**。设计见
> [DESIGN_v0.9-v0.10_mobile.md](DESIGN_v0.9-v0.10_mobile.md)。
> 切片进度：0.9.0 ✅ · 0.9.1 ✅ · 0.9.2 ✅ · **0.9.3 ✅（系统集成补齐）** · 0.9.4 ⏳（分发已落地，深链待排查）· 0.10.x 未开始。
>
> 0.9.0 的模拟器实测（CI 断言 + 截图）：`didFinishLaunching` → `window created 402x874`
> → `webview created` → `loading zilt://app/index.html` → `[assets] /index.html -> 200
> (text/html; charset=utf-8)` → `[assets] /styles.css`、`/app.js` 200 → `ipc invoke greet/add`
> → `page loaded`；截图里 demo 前端的自检表格已渲染（桌面专属项按设计 FAIL/NotSupported）。

## 1. 首版边界（先看这里）

| 能力 | iOS | 说明 |
|---|---|---|
| 单窗口 + WKWebView | ✅ | `UIApplicationMain` + `UIViewController` |
| 资产服务 `zilt://app/*` | ✅ | `WKURLSchemeHandler`，无本地端口 |
| IPC / 事件 / capability ACL | ✅ | 与桌面同一份 `ipc.runtime_js` |
| 多窗口 / 托盘 / 菜单 / 全局快捷键 | ❌ | `NotSupported`（移动端无此概念） |
| 插件 / headless / MCP / server | ❌ | 无子进程/Node；WASM 插件候选 v0.11+ |
| 应用内更新器 | ❌ | 走 App Store |
| 分享 / 触觉 / 通知 / Keychain / 安全区 | ⏳ | 0.9.2–0.9.3 逐切片补 |

## 2. 目录与构建

```text
src/zilt/platform/ios/backend.zig   iOS 后端（UIKit + WKWebView，单窗口）
src/mobile_ios_main.zig             导出 zilt_ios_start()（持有应用 Config）
templates/mobile/ios/               zilt mobile init 产出的壳工程模板
  Info.plist · main.m · build.sh · project.yml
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
| 文档/照片选择 | ⏳ | 需要 picker delegate（异步）；与 Android SAF 一起在 0.10 定义统一 API |
| Keychain 加密 store | ⏳ | 与 Android Keystore 一起做（0.10），先保持 store 的平台语义一致 |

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
- 资产 origin 是 `zilt://app`（CSP 按此生成）；Android 将是 `https://zilt.app`。
- 首版只支持首窗口：iPad 多场景（UIScene）与 Android 多 Activity 留待后续。
- 模拟器 ≠ 真机：安全区/键盘/旋转的实测清单在 0.9.2 补。
