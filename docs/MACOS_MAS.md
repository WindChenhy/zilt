# macOS App Store（MAS）打包与合规

> v0.7.4 交付：可提交的 `.pkg` 生成路径 + App Sandbox 能力降级矩阵 + 合规清单。
> 账号/证书侧由用户走 App Store Connect（本仓库不保存凭据）。

## 1. 命令

```bash
# 本地/CI 结构校验（无证书 → 未签名 pkg）
bash scripts/macos/bundle-mas.sh

# 真正提交 App Store（注入证书）
ZILT_MAS_APP_IDENTITY="3rd Party Mac Developer Application: Your Team (XXXXXXXXXX)" \
ZILT_MAS_INSTALLER_IDENTITY="3rd Party Mac Developer Installer: Your Team (XXXXXXXXXX)" \
bash scripts/macos/bundle-mas.sh
```

产物（`.zilt-out/macos-mas/`）：

| 文件 | 说明 |
|---|---|
| `Zilt.app` | Universal（arm64 + x86_64）应用束 |
| `mas-entitlements.plist` | App Sandbox entitlements（见 §3） |
| `package-mas.sh` | sandbox codesign + `productbuild` 打包脚本 |
| `Zilt.pkg` | 可上传 App Store Connect 的安装包（未签名时仅供结构校验） |

`Info.plist` 在 MAS 模式额外写入：

- `ITSAppUsesNonExemptEncryption=false`——系统提供的 TLS（WKWebView/NSURLSession）
  与 ed25519 更新签名不属于“非豁免加密”；若应用新增自研密码算法，须改为 `true`
  并在 App Store Connect 提交出口合规材料。
- `NSCameraUsageDescription` / `NSMicrophoneUsageDescription`（已有）。

## 2. 能力降级矩阵（App Sandbox）

| 能力 | Developer ID（现状） | MAS（Sandbox） | 说明 |
|---|---|---|---|
| 窗口/托盘/菜单/通知 | ✅ | ✅ | 进程内 AppKit API |
| WKWebView + custom scheme 资产 | ✅ | ✅ | 进程内 scheme handler |
| `fetch`/`ws`（出站网络） | ✅ | ✅ | `network.client`；`ws://127.0.0.1` 亦需 |
| 深链 / 文件关联 | ✅ | ✅ | Info.plist 声明 |
| fs 读（`appData`/`appCache`/`appLog`） | ✅ | ✅ | 容器内路径自动映射 |
| fs 读（任意路径） | ✅ | ⚠️ 仅用户选择 | `files.user-selected.read-write`；ACL 的绝对路径 scope 需改为选择器 |
| fs 写（任意路径） | ✅ | ⚠️ 仅用户选择/下载目录 | `downloads_folder` 可选开启 |
| `shell.openUrl` / `openPath` / `reveal` | ✅ | ✅ | NSWorkspace；reveal 受 TCC 提示 |
| `shell.spawn`（任意子进程） | ✅ | ❌ | Sandbox 禁止；文档化限制（v0.7.x 不提供降级路径） |
| 插件（进程外 MCP 子进程） | ✅（v0.7.6 起） | ❌ | 非 MAS 已接插件宿主；MAS 沙箱下不可实现（子进程携带 `inherit` 也需同 Team 签名） |
| 更新器（下载 + 替换 .app） | ✅ | ❌ | MAS 必须走 App Store 更新；自更新器在沙箱内不可写应用束 |
| 本地 HTTP 服务器（如启用） | ✅ | ⚠️ | 需追加 `network.server`；默认关闭 |
| 全局快捷键 | ✅ | ⚠️ | 受 Accessibility 授权影响，与沙箱无关 |

**结论**：MAS 版定位“WebView + 窗口/系统集成 + 网络”，不可用面（shell.spawn、插件、
自更新器）须在应用层面关闭或提示；主分发渠道仍为 GitHub + DMG（Developer ID + 公证）。

## 3. Entitlements 理由

```xml
com.apple.security.app-sandbox                        # MAS 必需
com.apple.security.network.client                     # 页面/后端出站请求
com.apple.security.device.camera                      # getUserMedia 视频
com.apple.security.device.audio-input                 # getUserMedia 音频
com.apple.security.files.user-selected.read-write     # 用户选择文件读写
```

MAS 不启用 hardened runtime 的 `cs.allow-jit` / `cs.allow-unsigned-executable-memory`
（WebKit 的 JIT 在 Apple 签名的 WebContent 进程内，应用自身不需要）。Developer ID
分发继续使用 `src/pack_macos.zig` 生成的 `entitlements.plist`（含 JIT 例外）。

## 4. 提交清单

1. Apple Developer Program 账号 + App Store Connect 应用记录（Bundle ID = `app.zilt.desktop`）。
2. 证书：`3rd Party Mac Developer Application`（签名 .app）+ `3rd Party Mac Developer Installer`
   （签名 .pkg）；在 `bundle-mas.sh` 中用 `ZILT_MAS_*_IDENTITY` 注入。
3. 版本：`CFBundleShortVersionString` / `CFBundleVersion` 与 App Store Connect 一致。
4. 截图、描述、隐私政策 URL（若采集数据）；相机/麦克风用途串已内置。
5. 出口合规：默认 `ITSAppUsesNonExemptEncryption=false`；新增密码算法时改 true 并提交材料。
6. 上传：`xcrun altool --upload-app -f Zilt.pkg -t macos`（或 Transporter）。
7. 审核备注：说明 shell.spawn/插件/自更新器在 MAS 变体不可用（§2）。

## 5. 已知限制（R-0.7d）

- 沙箱内的绝对路径 fs scope 需要应用改用“用户选择”语义（`dialog`/拖放获取路径）；
  v0.7.4 只交付矩阵与打包路径，不自动改写应用配置。
- 非 MAS 的 macOS 后端已在 v0.7.6 接入插件宿主；MAS 沙箱下插件子进程仍不可运行
  （应用需在 MAS 变体关闭 `Config.plugins`）。
- CI 的 macOS 产物为未签名 pkg（无 Apple 证书 secrets）；签名/上传由用户侧完成。
