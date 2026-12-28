# Zilt 1.0.1 发布说明

> 发布日期：**2026-12-28**。`1.0.1` 为 **patch release**：不删除、不改名、不破坏 1.0.0 冻结面（能力 77 / `window.zilt` 顶层 46 / CLI 14 / WML 6 / 插件 manifest 字段 10 / 反向 RPC 3）。
> 切片验收与 CI 证据见 [`ACCEPTANCE_v1.0.1.md`](ACCEPTANCE_v1.0.1.md)；tag 发布流水线见 [`RELEASE_PIPELINE.md`](RELEASE_PIPELINE.md)。

## 亮点（1.0.1-a ~ j）

- **发布链（1.0.1-a / b）**：`scripts/release-assets.mjs` 收集各平台产物、规范命名并生成 `SHA256SUMS.txt` + `release-manifest.json`（`verify` 防篡改）；`scripts/release-signing.mjs` 按 secrets 存在性解析 Windows Authenticode / macOS Developer ID + 公证 / Linux GPG 状态并写入 manifest 与 Release 说明；tag 流水线新增 `macos-release`（Universal DMG + MAS pkg，secret-gated codesign/notarytool）与 `linux-test` 的 GPG 签包；`release` 聚合三平台产物并支持 `--require-signed` 严格门禁。
- **桌面文件关联（1.0.1-c）**：macOS `Info.plist` 写 `CFBundleDocumentTypes`（扩展名 + 自定义 UTI）与 `UTExportedTypeDeclarations`，后端 `application:openFiles:` → `openFiles {files}` 事件；Linux `.desktop` 写 `MimeType=` 与 `Exec=… %U`，deb `postinst` 逐扩展名 `xdg-mime default`；Windows NSIS 支持多扩展名；打包期由 `ZILT_INSTALLER_SCHEME` / `ZILT_INSTALLER_EXT` 注入。
- **macOS 平台一致性 I（1.0.1-d）**：`autostart`（LaunchAgent plist）、`window_key_bindings`（`ZiltWindow` 子类 + 纯逻辑匹配）、`resize_dragging`（主线程鼠标跟踪 + 纯几何）、`prevent_overflow`、`hide_on_focus_lost`、`fs_watch` 同批 inode 配对 `renamed_old/renamed_new`；能力 41→46。
- **macOS 平台一致性 II 与 WebView profile（1.0.1-e）**：macOS 补齐 `tray_attach_window`（左键 toggle/右键菜单）、`window_mask`（CALayer alpha mask 渲染裁剪）、`per_window_proxy`（**macOS 未登记**：WebKit `proxyConfigurations` 仅 Swift overlay 暴露、无 ObjC 构造入口；`window.create({proxy})` 仅独立存储隔离并记日志）、`data_partition`（`dataStoreForIdentifier:` + `clearStorage({partition})` 删除）、`child_webview`（`webviews.*`：create/remove/navigate/setBounds/focus/list/eval/reparent/setUserAgent/setBrowserAccelerators；子 CDP `NotSupported`）；iOS `window.create({partition, incognito})` 与 `clearStorage({partition})`；共享纯逻辑 `src/zilt/webview_profile.zig`（分区名清洗/确定性 UUID/代理解析）；能力 macOS 46→51（随后 1.0.1-i 再 +1）、iOS 28→30。**Android 无每窗存储/无痕 API，不登记并明确文档化**。
- **`window.open` 新窗口策略（1.0.1-f）**：macOS `WKUIDelegate` 补齐四态（`deny`/`external`/`new_window`/`hook`）与 `webview.new_window` 事件及 `newWindowDecision` 回传（缺省 fail-closed）；移动端未接策略钩子（边界文档化）。
- **插件宿主 IPC 强制隔离（1.0.1-g）**：反向 RPC 白名单、manifest scope 逐项强制（`ScopeDenied`/`Blocked`）、settings schema 限定、事件白名单，拒绝写入插件日志审计（`proxy <kind> denied: <msg>` / `reverse RPC denied: <msg>`）。
- **跨平台自动化（1.0.1-h）**：`zilt shot` 三桌面端一致（Windows CDP / macOS AppKit 快照 + 有界 runloop / Linux WebKitGTK 快照 + X11 回退）；Agent MCP `shot` 取消 Windows-only；虚拟输入 `input.*` 仍仅 Windows（其它平台显式 `NotImplemented`）。
- **跨平台二进制 IPC 与 macOS 更新器（1.0.1-i）**：新增 `src/zilt/binary_frame.zig`（ZBF1 帧：seq/total/chunk_len + 逐帧 fnv1a32，32 KiB/帧）；runtime `__ziltBinaryFrame`（累积校验后发射既有 `__zilt.sharedBuffer`，旧单次 base64 入口保留回退）；macOS/Linux 切换帧化通道并登记 `binary_ipc`（非零拷贝边界文档化）；macOS 更新器新增裸二进制差分（`.app` 束因整束签名仍全量 staging）与 `auto_restart`/重启接力 helper（3s 健康观察 + `.zilt-old` 回滚）。

## 平台能力清单

| 平台 | 能力项 | 1.0.0 → 1.0.1 |
|---|---:|---|
| Windows | 63 | 不变 |
| Linux | 55 | 54 → 55（`binary_ipc` 帧化通道） |
| macOS | 51 | 41 → 46（1.0.1-d）→ 50（1.0.1-e；`per_window_proxy` 边界不登记）→ 51（1.0.1-i `binary_ipc`） |
| iOS / iPadOS | 30 | 28 → 30（`data_partition`、`incognito`） |
| Android | 28 | 不变（无每窗 profile API，边界已文档化） |

枚举总数仍为 **77**；移动端对等 28 项，iOS 另加 2 项。

## 安全

- 审计口径与 1.0.0 一致：内部深度审计（`docs/security/AUDIT-2026-12-26.md`，11 项发现全部修复并带回归）**不是独立第三方认证外审**；第三方外审（R-7）仍未委托/未执行，本发布不声称已通过外部审计。
- 1.0.1-g 增插件宿主反向 RPC 强制与拒绝审计；1.0.1-e 的 `WKWebsiteDataStore` 清理/删除回调使用唯一的全局 no-op block（不读取结果、不访问 descriptor），WebKit API 全部运行时 selector 探测。

## 已知边界

- 真机验证（V-1）暂缓：macOS / Linux / iOS 行为以 CI（macOS runner / Linux Xvfb / 模拟器）与编译对齐为验证边界。
- `window_mask`（macOS）仅渲染裁剪，点击命中区仍为窗口矩形（AppKit 无 `SetWindowRgn` 等价 API）。
- `data_partition` 依赖 macOS 14+ / iOS 17+ WebKit API；低系统回退默认存储并记日志（不伪称隔离）。macOS `per_window_proxy` 不登记：`WKWebsiteDataStore.proxyConfigurations` 仅 Swift overlay 暴露、无 ObjC 配置类，`window.create({proxy})` 只做独立存储隔离。
- 二进制 IPC（macOS / Linux）为 base64 文本帧化通道、非零拷贝（帧级校验/内存峰值受控）；Windows 为 SharedBuffer 零拷贝。
- macOS 更新器差分仅裸二进制；`.app` 束更新走整束全量 staging（codesign/公证覆盖整束）。
- `window.open` 策略钩子移动端未接；Android 窗口级 profile 未实装。
- 发布签名/公证状态：以 Release 说明与 `release-manifest.json` 的 `signing` 字段为准；仓库未配置 secrets 时如实标记 `unsigned` / `not_configured`，不宣称已签名或已公证。

## 升级提示

- 1.0.0 用户可直接升级；API 冻结面保持兼容，无新增弃用项。
- 版本同步：`build.zig.zon` / `src/project.zig` / `npm/create-zilt-app/package.json` → `1.0.1`；`docs/PLUGIN_API.md` 已重新生成。
