# 移动端分发清单（iOS v0.9.4 / Android v0.10.4）

> 对应设计 [DESIGN_v0.9-v0.10_mobile.md](DESIGN_v0.9-v0.10_mobile.md) §4 与 §5。
> CI 只做**模拟器 + 未签名**验证；真机 / TestFlight / App Store / Play 提交需证书或
> Play Console 权限，走人工。

## 1. 包内必须存在的文件

```text
ZiltApp.app/
  ZiltApp                  # 可执行（clang 链接 libzilt.a）
  Info.plist               # 必须含 CFBundleExecutable / CFBundleIdentifier / CFBundleURLTypes
  PrivacyInfo.xcprivacy    # 隐私清单（App Store 2024-05 起强制）
  PkgInfo
```

`ios/build.sh` 会自动固化 `CFBundleExecutable`（模板里的 `$(EXECUTABLE_NAME)` 是 Xcode 变量）
并拷入 `PrivacyInfo.xcprivacy`；缺隐私清单时脚本会告警。

## 2. 隐私清单要声明什么

Zilt 框架**不采集任何用户数据**（`NSPrivacyTracking=false`、`NSPrivacyCollectedDataTypes` 为空）。
需要声明的是 Required Reason API：

| API 类别 | reason | 用途 |
|---|---|---|
| `NSPrivacyAccessedAPICategoryUserDefaults` | `CA92.1` | 应用自身设置/窗口状态 |
| `NSPrivacyAccessedAPICategoryFileTimestamp` | `C617.1` | 设置与日志落盘（应用容器内）|

应用若额外使用（SystemBootTime / DiskSpace / ActiveKeyboard 等），需在应用自己的
`PrivacyInfo.xcprivacy` 里追加——合并规则由 App Store 按 bundle 聚合。

## 3. 真机签名（人工）

```bash
zilt mobile build --platform ios --release        # device 产物，未签名
codesign -f -s "Apple Distribution: <Team>" \
  --entitlements ios/ZiltApp.entitlements build/ios-device-arm64/ZiltApp.app
xcrun altool --upload-app -f ZiltApp.ipa -t ios --apiKey ... --apiIssuer ...
```

需要的东西（都不在仓库里）：

- Apple Developer Program 账号 + Team ID
- Distribution 证书与 provisioning profile（或用 `-allowProvisioningUpdates` 让 Xcode 拉）
- `ios/ZiltApp.entitlements`：至少 `application-identifier`、`com.apple.developer.team-identifier`；
  如用推送/关联域再加对应 key
- App Store Connect 的 App 记录 + 隐私问卷（按 §2 的表填）

## 4. 上架前自检清单

- [ ] `Info.plist`：`CFBundleIdentifier` 与 App Store Connect 一致；`MinimumOSVersion` 15.0
- [ ] `PrivacyInfo.xcprivacy` 在包内且 reason code 与上表一致
- [ ] 深链 scheme（`CFBundleURLTypes`）与实际用法一致；App Links 需额外 `associated-domains`
- [ ] 图标：`Assets.car` 或 `CFBundleIcons`（当前模板未带图标资源，上架前需补）
- [ ] 截图/文案：需体现「首版只支持单窗口、无插件/无 MCP」的边界（避免宣传与实际不符）
- [ ] 出口合规：`ITSAppUsesNonExemptEncryption=false`（Zilt 只用标准 TLS）
- [ ] TestFlight 内测通过后再提交审核

## 5. 明确不做（首版）

- 应用内更新器（商店更新）
- 插件 / headless / MCP / server
- 多窗口（iPad UIScene / Android Activity Embedding）
- 移动端 WebDriver 自动化产品化（XCUITest / UiAutomator 冒烟后续补）

## 6. Android 分发（v0.10.4）

### 6.1 产物

```bash
zig build mobile-android-lib              # NDK r27；arm64-v8a + x86_64
zilt mobile build --platform android      # debug APK
zilt mobile build --platform android --release   # AAB（未签名）
# → android/app/build/outputs/bundle/release/app-release.aab
```

CI 只验证 debug APK（模拟器 x86_64）与 `zilt://app` 深链；AAB/Play 内测由人工执行。

### 6.2 Play Console 清单

- [ ] `applicationId` 与 Play Console 应用一致（`zilt mobile init -n` 派生，或手改
      `android/app/build.gradle.kts`）
- [ ] `versionCode` / `versionName` 递增（模板当前固定 1 / `__APP_VERSION__`）
- [ ] 上传密钥：`keytool -genkeypair` 生成 upload keystore，在 `app/build.gradle.kts`
      配 `signingConfigs.release`（仓库不保存 keystore/密码）
- [ ] `bundleRelease` 后确认 AAB 内含 `lib/arm64-v8a/libzilt.so` 与 `assets/zilt/index.html`
- [ ] 权限文案：`POST_NOTIFICATIONS` / `CAMERA` / `RECORD_AUDIO` 在 Play 数据安全表单
      按实际用途申报（模板已声明，但应用可裁剪）
- [ ] App Links：`https://zilt.app/.well-known/assetlinks.json` 放置签名证书指纹后，
      把 manifest 的 `autoVerify` 改为 `true`
- [ ] 图标：模板 `res/drawable/ic_launcher.xml` 是占位；上架前替换为自适应图标（mipmap-anydpi）
- [ ] 目标 API：`targetSdk 35`、`minSdk 26`（Android 8.0）
- [ ] 明确边界文案：「首版只支持单窗口、无插件/无 MCP、无应用内更新」

### 6.3 常见失败

| 现象 | 原因 / 处理 |
|---|---|
| `mobile-android-lib` 报找不到 NDK | 设置 `ANDROID_NDK_ROOT` 或装 `$ANDROID_HOME/ndk/27.0.12077973` |
| Gradle 找不到工程 | 用 `-p android`（`zilt mobile build` 已内置）|
| 资产 404 | 确认 `frontend/index.html` 存在；Gradle `syncWebAssets` 会复制到 `assets/zilt` |
| `__ziltDeliver is not a function` | runtime 未注入：检查 document-start 是否支持，或 HTML 兜底注入 |
| 通知不弹 | Android 13+ 需 `POST_NOTIFICATIONS` 运行时权限（CI 用 `pm grant`）|
