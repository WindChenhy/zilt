# iOS 分发清单（v0.9.4）

> 对应设计 [DESIGN_v0.9-v0.10_mobile.md](DESIGN_v0.9-v0.10_mobile.md) §4 的 0.9.4 切片。
> CI 只做**模拟器 + 未签名**验证；真机 / TestFlight / App Store 提交需证书，走人工。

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
- 多窗口（iPad UIScene）
- 移动端 WebDriver 自动化产品化（XCUITest 冒烟后续补）
