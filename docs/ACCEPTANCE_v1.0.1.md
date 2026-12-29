# v1.0.1 验收清单（2026-12-27 起）

> 对应 [`ROADMAP.md`](ROADMAP.md) v1.0.x 切片（`1.0.1-a` ~ `1.0.1-j`）。
> 范围决策（维护者 2026-12-27）：**真机验证（V-1）暂缓**（当前无真机条件）；**第三方独立外审（R-7）** 需外部委托；社区/生态类差距不列入。
> 纪律：只勾有**命令输出 / CI 断言**证据的项；未实施切片保持未勾；无凭据时不得把未签名产物写成已签名。

## 1.0.1-a 发布链 I：发布产物清单与校验

- [x] `scripts/release-assets.mjs`：按平台目录（`windows` / `linux-x64` / `linux-arm64` / `macos`）递归收集受支持扩展名（`.exe .zip .deb .rpm .AppImage .squashfs .dmg .pkg`，忽略 flatpak/spec/aur 等元数据），规范命名后生成 `SHA256SUMS.txt` + `release-manifest.json`（`schema/version/tag/commit/generated_at/checksums/signing/assets`）；`verify` 子命令校验资产大小、SHA-256、checksums 一致性并检出篡改；支持 `--require-platforms`、签名三态（`signed|unsigned|not_configured`）、`--require-signed`。
- [x] `scripts/test-release-assets.mjs`：本地运行 **25/25 断言全过**（规范命名/排序、元数据忽略、manifest 字段、SHA256SUMS 格式、篡改检测与 CLI 非 0、重复名/缺失平台/未知平台/非法版本/非法 commit/空资产/符号链接、`--require-signed` 通过与被拒、`canonicalName`）。
- [x] `.github/workflows/ci.yml`：
  - Windows `test` 与 Linux GTK4 `linux-test` 步骤新增 `Release assets manifest tests (v1.0.1)`；
  - tag `release` 作业改为 `needs: [package, linux-test, linux-arm64]`，下载 Windows/Linux x64/Linux arm64 artifacts 到 `dist/release-input/<platform>/`；
  - Windows 签名步骤改为在该目录递归签名，并补齐 secret-gated 的签名工具构建步骤（`zig build -Doptimize=ReleaseFast`）；
  - 新增 `Stage release assets & generate checksums/manifest` 步骤调用 `release-assets.mjs stage/verify`，`Publish GitHub Release` 上传 `dist/release/*`（资产 + `SHA256SUMS.txt` + `release-manifest.json`）；缺证书/凭据时 `signing-windows=unsigned`、Linux 暂以 `unsigned`、macOS `not_configured` 如实记录。
- [x] 远端 CI 取证：提交 `9b3f89f` 主 CI `52128141507` **success**、macOS `52128141490` **success**（Windows / Linux GTK4 的 `Release assets manifest tests (v1.0.1)` 通过；tag 发布作业的完整验证在 1.0.1 发布时执行）。
- [x] macOS 资产与签名/公证接入、Linux GPG 签名接入：归入 1.0.1-b（当前 manifest 已预留字段并如实标记未配置/未签名）。

## 1.0.1-b 发布链 II：签名/公证与 macOS 发行接入

- [x] `scripts/release-signing.mjs`：按环境变量与实际平台目录解析签名状态（Windows Authenticode / macOS Developer ID + 公证 / Linux GPG），输出 `--flag=value` 参数行；`summary` 从 manifest 生成「签名与公证状态」Markdown 段（未全签时明确披露）。半配置 secrets（如缺密码/缺 identity/缺 team id）一律不算 `signed`。
- [x] `scripts/test-release-signing.mjs`：**23/23 断言全过**（三平台全量/缺失/半配置、`signingArgs`、`detectPlatforms`、`renderSigningSummary`、与 `release-assets` 的 `--require-signed` 联动、CLI args/json/summary）。
- [x] `scripts/linux/sign-release-packages.sh`：用 `LINUX_GPG_KEY_ID` + `LINUX_GPG_PRIVATE_KEY` 在临时 `GNUPGHOME` 内就地签 `dist/*_amd64.deb`（`_gpgorigin`）与 `dist/*.rpm`（`rpmsign --addsign`），并用 `gpg --verify` / 独立 rpmdb `rpm -K` 校验。
- [x] `.github/workflows/ci.yml`：
  - 新增 `macos-release` 作业（`v*` tag，`macos-15-intel`——规避 macos-15 arm64 队列饥饿；`bundle.sh`/`bundle-mas.sh` 显式交叉构建 `aarch64-macos` + `x86_64-macos` 双 slice 后 `lipo -create`，宿主架构无关）：secret-gated 导入 Developer ID 证书到临时 keychain → `bundle.sh`（Universal `.app` + DMG + codesign/公证）→ `bundle-mas.sh`（MAS pkg）→ 上传 `zilt-macos-universal`（`.dmg` + `.pkg`）→ 清理 keychain；
  - `linux-test` 作业新增 `LINUX_GPG_*` env 与 `Sign release packages (GPG, secret-gated)` 步骤（无 secrets 跳过）；
  - `release` 作业 `needs` 增加 `macos-release`，下载 `zilt-macos-universal` 到 `dist/release-input/macos`；新增 `Resolve signing state` 步骤；`stage` 增加 `--require-platforms windows,linux,macos`，由 `workflow_dispatch.inputs.require_signed` 或 `vars.ZILT_REQUIRE_SIGNED == 'true'` 控制 `--require-signed`；
  - `Publish GitHub Release` 后用 `gh release view/edit` 把签名/公证状态段追加到 Release 说明；
  - Windows `test` 与 Linux GTK4 步骤新增 `Release signing state tests (v1.0.1)`。
- [x] 文档：新增 [`RELEASE_PIPELINE.md`](RELEASE_PIPELINE.md)（流程、secrets 表、严格门禁、本地验证命令），同步 `ROADMAP.md` 与 `ZILT.md` 文档索引。
- [x] 远端 CI 取证：提交 `37f6fa0` 的 CI run `52277251938` **success**（Windows / Linux GTK4 含 `Release signing state tests (v1.0.1)` 通过）、macOS run `52277251875` **success**（arm64 队列超时经 infra rerun 后通过）。tag 发布作业（`macos-release` 构建 + `release` 聚合/签名状态/Release 说明）已在 1.0.1 发布时执行并验证，取证见 1.0.1-j。

## 1.0.1-c 桌面文件关联（macOS / Linux）

- [x] `src/zilt/pack_formats.zig`：新增 `normalizeFileExt` / `parseFileExts` / `fileAssociationMime` / `fileExtBody` 与 `PackMeta.schemes`、`PackMeta.file_exts`；`generateInfoPlistOpt` 在 `file_exts` 非空时生成 `CFBundleDocumentTypes`（`CFBundleTypeExtensions` + `LSItemContentTypes` 自定义 UTI `<app_id>.<ext>`）与 `UTExportedTypeDeclarations`；`generateDesktopFile` 在 `schemes`/`file_exts` 非空时写 `MimeType=`（`x-scheme-handler/<scheme>;application/x-<ext>;`）与 `Exec=... %U`（缺省保持旧输出逐字节不变）。
- [x] `src/pack_macos.zig`：读取 `ZILT_INSTALLER_SCHEME`（默认 `zilt`）与 `ZILT_INSTALLER_EXT`（多扩展名）注入 `PackMeta` 并传入 `PlistOptions`。
- [x] `src/zilt/platform/macos/backend.zig`：注册 `ZiltAppDelegate` 并设为 `NSApplication.delegate`，实现 `application:openFiles:` → `openFiles` 事件 `{files:[绝对路径…]}`（JSON 转义，仅在有文件时发送）；`registerClasses()` 提前到 `finishLaunching` 之前。
- [x] `src/pack_linux.zig`：读取 `ZILT_INSTALLER_SCHEME`（兼容 `ZILT_DEB_SCHEME`）与 `ZILT_INSTALLER_EXT`；deb/AppDir 的 `.desktop` 含 `MimeType` 与 `%U`；deb `postinst` 逐扩展名 `xdg-mime default <desktop> application/x-<ext>`；AppDir/rpm 用 `desktop_entry.formatExec(..., "%U")`。
- [x] `src/tools/bundle.zig`：Windows NSIS `ZILT_INSTALLER_EXT` 改为 `parseFileExts` 支持多扩展名（旧单值兼容）。
- [x] 单测：`zig test src/zilt/pack_formats.zig` **36/36**（新增 `v1.0.1-c` 3 项：ext 规范化/MIME、Info.plist 文档类型、`.desktop` MimeType/%U）；Linux `deep_link.zig` 既有测试覆盖文件路径参数分类到 `deepLink.files`。
- [x] 交叉编译：`zig build -Dtarget=aarch64-macos -p .zilt-out/macos` 通过；`zig build` 通过。
- [x] 远端 CI 取证：提交 `75adae0`（含 c + d）macOS run `52279726025` **success**（macOS 冒烟通过，验证 c 的 `openFiles` delegate/注册顺序修复与 d 的全部 macOS 变更）；主 CI `52279725882`（`75adae0`）与 `52304105206`（`9cef67e`）**success**，Linux GTK4 `Packaging (deb / AppDir / squashfs / flatpak / rpm spec)` 步骤 success（含 `.desktop` MimeType/%U/postinst 生成链）。

## 1.0.1-d macOS 平台一致性 I：autostart / 窗口行为 / fs_watch

- [x] `src/zilt/platform/macos/autostart.zig`：LaunchAgent 路径（`~/Library/LaunchAgents/<app_id>.plist`）、plist 渲染（XML 转义 + 多参数）、解析与状态判定；后端 `system_fn .autostart` 实现 query / enable / disable / toggle（返回 `{enabled, command}` 与 Linux/Windows 同语义）。
- [x] `src/zilt/keybinding.zig`：窗口级按键绑定纯匹配（单字符大写 / F1-F12；修饰符必须完全一致）；macOS `ZiltWindow` 运行时子类覆写 `keyDown:` / `performKeyEquivalent:`（未匹配时经 `class_getInstanceMethod` + `method_getImplementation` 调用 `NSWindow` 父类实现），匹配后发送 `windowKeyBinding {id}`；`window.create({keyBindings})` 存入 `WinState.key_bindings`。
- [x] `resize_dragging`：主线程 `nextEventMatchingMask` 鼠标跟踪循环（`NSLeftMouseDragged`/`NSLeftMouseUp` + `mouseLocation` 绝对位移），几何计算提取到 `src/zilt/window_geometry.zig`（`resizeByEdge` 四边/角 + 最小 120×80）；替换原“AppKit 无 startResize API”占位。
- [x] `prevent_overflow`：`windowDidMove` / `windowDidResize` 后按 `NSScreen.visibleFrame` 调用 `clampToVisible` 夹回工作区（无变化不触发 setFrame，避免通知循环）。
- [x] `hide_on_focus_lost`：`windowDidResignKey` 时对带标记窗口 `orderOut:`。
- [x] `src/zilt/platform/macos/fs_watch.zig`：`Entry`/`ScanEntry` 记录 inode；同一次重扫内消失+新增同 inode 同类型配对为 `renamed_old` + `renamed_new`（其余仍 `removed`/`added`）；递归新目录补挂 watch；纯 `testDiff` 同步支持并新增 rename 配对用例（含类型不同不配对的反例）。
- [x] 能力清单/文档同步：`macos_target_capabilities` 新增 `autostart` / `window_key_bindings` / `resize_dragging` / `prevent_overflow` / `hide_on_focus_lost`（41→46），`must_have`/`must_not_have` 漂移测试、ZILT §2 表与计数、README 平台表/能力矩阵、`API_FREEZE.md` 计数同步。
- [x] 本地验证：`zig test src/zilt/keybinding.zig` 2/2、`zig test src/zilt/window_geometry.zig` 2/2、`zig build test` **664/667**（2 skip，仅既有 AppContainer 失败）、`zig build check-docs` / `check-governance` 通过、`zig build -Dtarget=aarch64-macos -p .zilt-out/macos` 与 11 个 macOS 测试二进制编译通过。
- [x] 远端 CI 取证：macOS run `52279726025`（提交 `75adae0`，含 c+d）**success**（macOS 冒烟覆盖 d 的 autostart/按键/拖拽/溢出/失焦/fs_watch）；主 CI `52279725882`（`75adae0`，Windows / Linux GTK4 单测）与 `52304105206`（`9cef67e`）均 **success**。

## 1.0.1-e macOS 平台一致性 II 与 WebView profile

- [x] `src/zilt/webview_profile.zig`（新建）：分区名清洗（`sanitizePartition` 与 Linux 同口径 + `validPartitionName`）、确定性 UUID（`partitionUuid(app_id, partition)` / `proxyUuid(proxy)`，RFC 4122 v5 位 + `formatUuid`）、每窗代理串解析（`host:port` / `http(s)://` / `socks(5|5h)://` / `[::1]:port` / userinfo 忽略 / 非法输入拒绝，`wkProxyType` 映射）；`zig test` **3/3**。
- [x] macOS `tray_attach_window`：`config.tray.attach_window` 非空时 `NSStatusItem.button` 装 `trayAttachAction:`（左键 toggle 附着窗口显示/隐藏、右键 `popUpStatusItemMenu:` 弹菜单；菜单由 `tray_menu` 自持不挂 `statusItem.menu`）；`toggleWindowByLabel` 支持主窗口 `"main"` 与次窗口 `label`；`WinState.label` 记录窗口 label。
- [x] macOS `window_mask`：`window.create({mask})` → `NSImage` → `CGImage` → `CALayer` alpha mask（窗口 `opaque=false` + 透明背景 + `setWantsLayer:`；`windowDidResize` 同步 mask layer frame）。**边界**：无 `SetWindowRgn` 等价 API——渲染裁剪生效，点击命中区仍为窗口矩形（文档化）。
- [ ] macOS `per_window_proxy`（**未登记**，WebKit 边界）：`window.create({proxy})` 建独立 `WKWebsiteDataStore`（`proxyUuid`，profile 隔离生效），但代理**不生效**——macOS 15 runner 实测 `WKWebsiteDataStore.proxyConfigurations` 是 WebKit 的 **Swift overlay** API（`Network.ProxyConfiguration`，无 ObjC 配置类；`setProxyConfigurations:` selector 存在而 `WKProxyConfiguration` 类不存在，日志 `per-window proxy unsupported on macOS: WebKit proxyConfigurations is Swift-overlay only`）。按纪律**移出 macOS 能力清单**（`must_not_have`）、文档如实标注；需 Swift 桥接或私有 SPI 才能落地。
- [x] macOS `data_partition`：`webviews.create({partition})` / `window.create({partition})` → `WKWebsiteDataStore dataStoreForIdentifier:`（无痕优先）；`webview.clearStorage({partition})` → `removeDataStoreForIdentifier:completionHandler:`（全局 no-op block）；无 partition → `removeDataOfTypes:modifiedSince:completionHandler:` 清默认存储全类型数据；`ipc.WindowOptions.partition` + `webview.ClearStorage.partition` + `builtin` 解析接线。
- [x] macOS `child_webview`：`system_fn .webviews` → `runWebviewsOp`：create（子 WKWebView + 独立配置/分区/UA/初始 bounds，左上→底左坐标换算，`NSViewMinYMargin` 贴顶）/ remove / navigate / setBounds / focus / list（按窗口过滤，含 partition/UA/browser_accelerators）/ eval（包装脚本 → `__zilt.macosChildEvalResult` → `finishChildEval` → `webviewEval {rid,id,ok,value|error}`）/ reparent（跨窗口摘挂 + 坐标重算）/ setUserAgent / setBrowserAccelerators（仅记录，与 Linux 同）/ cdp（`NotSupported`）；消息路由 `windowIdForWebview` 支持子 webview 内 `window.zilt` 调用；`windowJson` 增 `child_webviews` 计数。
- [x] iOS：`window.create({partition, incognito})`（`WinProfile` 按窗口登记，`onViewDidLoad` 应用 `WKWebsiteDataStore`；scene 断开释放）；`webview_request_fn` 挂 `webviewRequestImpl` 实现 `clearStorage`（分区删除 / 默认存储全量清理）；`ios_capabilities` 增 `data_partition`、`incognito`。
- [x] 能力清单/文档同步：`macos_target_capabilities` 46→50（新增 `data_partition`/`child_webview`/`window_mask`/`tray_attach_window`；`per_window_proxy` 因 WebKit 边界不登记，1.0.1-i 再 +`binary_ipc`→51）、`ios_capabilities` 28→30；`must_have`/`must_not_have` 更新；移动端对等检查允许**平台独占项**（`data_partition`/`incognito` 仅 iOS——Android WebView 无每窗存储/无痕 API，`clearStorage` 仍只清全量），`check_docs` 在清单不等时必须匹配 README 的「移动端（iOS N / Android M，对等 K 项…）」如实说明；`docs/ZILT.md` §2/§4.14/§5.2、`README.md`、`docs/API_FREEZE.md` 计数同步。
- [x] 本地验证：`zig test src/zilt/webview_profile.zig` 3/3；`zig build test` **669/672**（2 skip，仅既有 AppContainer 环境失败）；`zig build check-docs` / `check-governance` 通过；`zig build -Dtarget=aarch64-macos -p .zilt-out/macos` 通过；`zig build mobile-ios-lib` 通过。
- [x] macOS 冒烟新增断言（`runProfileProbe`，并入 window ops `good`）：`tray attach`（主窗口可见性 toggle 并恢复）、`data partition`（partition/proxy 不同 UUID 返回不同且非默认的 store）、`per-window proxy`（信息性日志 `supported=false`，不计入 `ok`）、`profile clear`（`clearStorage({partition})` 返回 `{}`）、`child webview`（create/list/setBounds/focus/setUserAgent/remove + `child_webviews` 计数）、`window mask`（1x1 PNG → mask layer 挂载 + 窗口非 opaque）——远端实测结果见下条取证。
- [x] 远端 CI 取证：提交 `2073c5d`：CI run `52284069052` **success**（Windows / Linux GTK4 单测）、Android `52284069031` **success**；macOS `52284069325` 仅 `per-window proxy` 探针失败（`WKProxyConfiguration class missing`）→ 按边界改探测并移出能力清单；iOS `52284069060` cancelled（队列基础设施抖动，后续 `f99ee10` iOS `52285182752`、`0bbbb53` iOS `52287773041` **success**）。修复后提交 `0b74f5f`：macOS `52291438215` **success**，冒烟日志确认 `tray attach ok=true` / `data partition ok=true` / `profile clear ok=true` / `child webview ok=true` / `window mask ok=true` / `window ops ok=true`（`per-window proxy supported=false` 为文档化边界）。
- [ ] 未纳入本切片：Android 窗口级 profile 隔离/删除（WebView 数据目录进程级、无每窗无痕 API；已在 §2.8/README 边界说明，后续若 Android 提供 API 再补）；macOS `per_window_proxy`（WebKit Swift-overlay API 边界，见上）。

## 1.0.1-f `window.open` 新窗口策略扩展（macOS / 移动端）

- [x] macOS `src/zilt/platform/macos/backend.zig`：`ZiltUIDelegate` 注册 `webView:createWebViewWithConfiguration:forNavigationAction:windowFeatures:`；按 `config.webview.new_window` 四态处理并发送 `webview.new_window {url, policy, request_id?, is_user_initiated}`：`deny` 拒绝；`external` 经 `openShellTarget(.url)`（NSWorkspace）打开系统浏览器；`new_window` 经 `spawnPolicyWindow`（`spawnWindowEntry`）新建 Zilt 窗口加载目标 URL；`hook` 登记 `pending_new_windows` 并回传 `request_id`，`webviewRequest` 新增 `.new_window_decision` 分支按回传决策执行（缺省/未知 rid 报 `UnknownNewWindowRequest`，fail-closed 不打开窗口）。
- [x] 本地编译：`zig build -Dtarget=aarch64-macos -p .zilt-out/macos` 通过（macOS 后端 + 测试二进制编译在 CI 中由 macos.yml 复核）。
- [ ] iOS / Android 等价策略钩子：**未实施**（本轮仅 macOS；移动端保持平台 WebView 默认行为，边界已写入 ZILT §4.14 与 §2）。
- [x] 远端 CI 取证：提交 `b68fa56`（f）CI `52280958609` **success**、macOS `52280958493` **success**；后续含 e 修复的最终提交 `0b74f5f` macOS `52291438215` **success**、CI `52291438299` **success**（macOS 冒烟无回退）。

## 1.0.1-g 插件宿主 IPC 强制隔离

- [x] 复核并固化反向 RPC 白名单：仅 `zilt/fs` / `zilt/http` / `zilt/settings` / `zilt/cancel`；未知 `zilt/*` 回 `MethodNotFound`（`plugin_host.zig` `parseProxyFrame` + `buildProxyResponseCtx`）。
- [x] manifest scope 逐项强制：`zilt/fs` 资源命中 `permissions.fs` glob 否则 `ScopeDenied`；`zilt/http` 完整 URL 命中 `permissions.http` glob 否则 `Blocked`；`zilt/settings` 仅按 `contributes.settings` schema 读写；事件出站按 `subscribes` 白名单、入站 `zilt/plugin-event` 按 `provides.events` 白名单。
- [x] 拒绝审计：新增 `proxyErrorMessage()`（零分配提取 `error.message`）；`proxyWorker` 对错误响应写入插件日志 `proxy <fs|http|settings> denied: <msg>`，`handleReverseLine` 对未知方法写 `reverse RPC denied: MethodNotFound`。
- [x] 单测：新增 `v1.0.1-g: 反向 RPC 拒绝审计消息提取`（ScopeDenied / Blocked / MethodNotFound / 成功响应不触发 / 畸形错误行）；`zig build test` **665/668**（2 skip，仅既有 AppContainer 失败）。
- [x] 远端 CI 取证：CI run `52291438299`（`0b74f5f`）与 `52304105206`（`9cef67e`）**success**，Windows / Linux GTK4 的 `Plugin v2 checks (API docs / official plugins / E2E)` 与 `Unit tests` 步骤均 success。

## 1.0.1-h 跨平台自动化：`zilt shot` macOS/Linux + Agent 非 Windows 输入

- [x] `src/tools/shot.zig`：移除 Windows-only 提前返回，帮助文本/注释更新为三桌面平台（共享 `ZILT_SHOT_OUT`/`SETTLE_MS`/`TIMEOUT_MS` 环境契约、settle/timeout/PNG 魔数与尺寸校验不变）。
- [x] macOS `src/zilt/platform/macos/backend.zig`：读取 `ZILT_SHOT_*`；抽取 `capturePngBytes`（供 CDP 与截图共用）；新增有界 `shotLoop`（泵事件等 `page_loaded` → settle → 抓图 `writeFile` → `exit(0)`；超时/失败 `exit(1)`）；`finishLaunching` 条件包含 shot 模式。
- [x] Linux `src/zilt/platform/linux/backend.zig`：读取 `ZILT_SHOT_*` 并挂超时定时器；主窗口 `load-finished` 后 `maybeArmShot` → settle 定时器 → `startShotSnapshot`（`SnapshotTask.shot=true`）；`snapshotDone` 成功路径写 PNG 并退出、失败路径 `snapshotFail`；GTK4 X11 像素回退 `x11SnapshotFallback(..., shot)` 同样支持落盘退出。
- [x] Agent MCP：`shot` 工具取消 `win32` 限制（`scripts/agent-mcp.mjs`、`agent-mcp-core.mjs` 描述、`test-agent-mcp.mjs` 断言）；虚拟输入 `input.*` 保持显式 `NotImplemented`（Windows CDP `Input.*`；其它平台文案与平台矩阵文档化）。
- [x] 本地验证：`zig build` 通过、`zig build -Dtarget=aarch64-macos -p .zilt-out/macos` 通过、`node scripts/test-agent-mcp.mjs` 全过、`zig ast-check src/zilt/platform/linux/backend.zig` 通过。
- [x] 远端 CI 取证：CI run `52291438299`（`0b74f5f`）/ `52304105206`（`9cef67e`）Windows、Linux GTK4 构建/单测/冒烟全 success；macOS `52291438215` 构建/冒烟 success；Linux / macOS `zilt shot` 独立 CLI 冒烟未在 CI 单独执行（如实保留人工验证边界）。

## 1.0.1-i 跨平台二进制 IPC 与 macOS 更新器补齐

- [x] `src/zilt/binary_frame.zig`（新建）：ZBF1 帧格式（magic `ZBF1` + flags + seq/total/chunk_len + chunk + fnv1a32，32 KiB/帧）；`fnv1a32` / `frameCount` / `encodeFrame` / `decodeFrame` / `encodeAll` 纯逻辑；`zig test` **3/3**（已知向量、空/单/多帧往返、篡改/畸形帧拒绝）。
- [x] runtime（`src/zilt/ipc.zig` 尾部）：注入 `window.__ziltBinaryFrame(adJson, b64)`——逐帧校验 magic/长度/fnv1a32 → 按 rid 累积 → total 核对 → 发射既有 `__zilt.sharedBuffer {rid,size,sum,match}`；**旧 `__ziltSharedBufferArrived` 单次 base64 入口保留回退兼容**。
- [x] macOS（`src/zilt/platform/macos/backend.zig`）：`context()` 接 `post_binary_fn = postBinaryEntry`；载荷 `binary_frame.encodeAll` → 逐帧 base64 → `bin_queue` 经主线程 `drain` 用 `window.__ziltBinaryFrame` 投递（不重入 evaluate）；冒烟 `probe_js` 增 `window.zilt.binary.request(16 KiB)` 断言 `binOk` 并入 `ipc_ok`。
- [x] Linux（`src/zilt/platform/linux/backend.zig`）：`binaryPostIdle` 从单次 `__ziltSharedBufferArrived` 切换为逐帧 `__ziltBinaryFrame`（既有 smoke.js `binipc` 断言保持）。
- [x] 能力清单/文档：`macos_target_capabilities` 50→51、`linux_target_capabilities` 54→55（新增 `binary_ipc`；`must_have`/`must_not_have` 更新）；`ZILT.md` §2.3/§4.14/§5.2、`README.md` 平台表/矩阵/边界、`API_FREEZE.md` 计数同步；非零拷贝边界（仍 base64 文本、32 KiB/帧、帧级校验）明确文档化。
- [x] macOS 更新器差分：`tryPatchUpdateMacos`（裸二进制：基线 sha 校验 → 补丁下载 → sha256+ed25519 验签 → `patch.applyPatch` → 结果 sha256+ed25519 复核 → `stageBytes`；任一步失败回退全量）；`updaterFlow` 接入 `m.patch` 优先路径；**`.app` 束跳过差分**（codesign/公证覆盖整束，单文件替换会使签名失效 → 日志说明并全量 staging，边界文档化）。
- [x] macOS 更新器 `auto_restart`：`initUpdater` 记录 `Config.Update.auto_restart`；暂存成功且启用时 `restartToApply` 经 `spawnDetachedMacos` 拉起 `<exe> --zilt-restart <exe>`；`main()` 最早期经 `NSProcessInfo.arguments` 识别 `--zilt-restart` → `runRestartHelperMacos`（等 ppid==1 → 拉起新版观察 3s：退出码 5 重试 ≤5 次、非 0 退出 `rollbackStagedMacos`（`.app` 束或裸二进制）后重拉、存活视为健康）。
- [x] 本地验证：`zig test src/zilt/binary_frame.zig` 3/3；`zig build test` **672/675**（2 skip，仅既有 AppContainer 环境失败）；`zig build check-docs` / `check-governance`；`zig build -Dtarget=aarch64-macos -p .zilt-out/macos` 通过；`zig build mobile-ios-lib` 通过。
- [x] 远端 CI 取证：提交 `f99ee10`：CI run `52285182663` **success**（Windows / Linux GTK4 单测，含 `binary_frame` 单测与 Linux → GTK3 legacy 复跑通过）、iOS `52285182752` **success**、Android `52285182621` **success**；macOS `52285182766` 冒烟日志确认 `[binipc] queued 16384 bytes in 1 frame(s)` 与 `binOk:true`（该 run 仅因 e 的旧 proxy 探针失败）。修复提交 `0b74f5f` 的 macOS `52291438215` **success**（`binOk:true` + 全冒烟断言）；最终代码 CI `52291438299` **success**（attempt 2，attempt 1 为既有 GTK3 legacy 冒烟基础设施抖动）。
- [x] 边界说明（文档化）：WebKit 平台（macOS/Linux）无 SharedBuffer 零拷贝 API，帧化通道仍经 base64 evaluate 文本传输（非零拷贝，收益为帧级校验/可定位错误/内存峰值受控）；`.app` 束差分因整束签名约束不做（与 1.0 发行模型一致）；macOS 更新器差分/自动重启的运行期验证因无真机与更新源暂缓（编译 + 纯逻辑单测边界）。

## 1.0.1-j 1.0.1 收口、文档与发布

- [x] 版本 bump：`build.zig.zon` / `src/project.zig` / `npm/create-zilt-app/package.json` → `1.0.1`；`zig build gen-plugin-api` 重新生成 `docs/PLUGIN_API.md`（框架版本 **1.0.1**）；`scripts/audit-selfcheck.mjs` 版本守卫/文档存在性/报告字段同步 1.0.1（仍如实标注第三方外审未执行）。
- [x] 文档：新增 [`RELEASE_NOTES_1.0.1.md`](RELEASE_NOTES_1.0.1.md)；`COMPARISON_TAURI2_WAILS3.md` 收口行更新（开发体验 / 文件关联 / 更新器 / 命令行截图 / §10 映射状态）；`ROADMAP.md` 1.0.1 各切片状态回填。
- [x] 本地门禁：`zig build test` **672/675**（2 skip，仅既有 AppContainer 环境失败）；`zig build check-docs` / `check-governance`；`node scripts/audit-selfcheck.mjs`（static）**OK**；`node scripts/check-security-evidence.mjs`（failures: []）；`zig build -Dtarget=aarch64-macos -p .zilt-out/macos`；`zig build mobile-ios-lib`；`zig build`。
- [x] 远端全平台 CI：收口提交 `0bbbb53`：CI run `52287773297` **success**、iOS `52287773041` **success**、Android `52287773075` **success**；macOS `52287773037` 仅 `[plugin-menu] platform=macos location=tray ok=true` 断言失败（attach_window 模式未挂 statusItem.menu，插件探针改读 `tray_menu`）→ 修复提交 `0b74f5f`：macOS `52291438215` **success**、CI `52291438299` **success**（attempt 2；attempt 1 为既有 GTK3 legacy 冒烟抖动）。`0b74f5f` 仅改 macOS 探针，移动端代码与 `0bbbb53` 相同（末次 iOS/Android 均 success）。
- [x] tag `v1.0.1` 与 Release 验证：annotated tag `v1.0.1` 指向提交 `67f160d8e79b855182a989bf5309dc5684a187d1`；tag 发布 CI run `52526182495` **success**（Windows 单测/冒烟/NSIS+zip、Linux GTK4/GTK3/arm64 job、macOS `Package macOS (Universal DMG + MAS pkg)`、`Sign & Release` 全部 success）。`macos-release` 在 `macos-15-intel` 运行（发布过程中修复两处打包器宿主假设：`lipo` 改为显式交叉构建 `aarch64-macos`+`x86_64-macos` 双 slice 合并；`pack_macos.zig` `getEnv` 把空字符串 env 视同未配置，恢复 `ZILT_MACOS_IDENTITY=""` → ad-hoc `--sign -`），日志确认 `lipo` 双架构 `x86_64 arm64`、`CODESIGN=ok`、`Zilt.dmg`（7,687,821 B）、`Zilt.pkg`（6,457,839 B）。
  - Release URL：<https://github.com/WindChenhy/zilt/releases/tag/v1.0.1>（非草稿，`generate_release_notes` + 自动追加「签名与公证状态」披露表）。
  - 附件共 10 个：8 个规范命名二进制资产（`Zilt-1.0.1-universal.dmg`、`Zilt-1.0.1-universal.pkg`、`Zilt-1.0.1-x64-setup.exe`、`Zilt-1.0.1-x64.zip`、`Zilt-1.0.1-x64.deb`、`Zilt-1.0.1-x64.rpm`、`Zilt-1.0.1-x64.AppImage`、`Zilt-1.0.1-x64.squashfs`）+ `SHA256SUMS.txt` + `release-manifest.json`。
  - 本地下载全部附件后执行 `node scripts/release-assets.mjs verify` → **`verify OK (8 assets)`**；manifest `version=1.0.1`、`commit=67f160d8e79b…` 与 tag 提交一致。
  - 签名状态字段如实披露：`windows=unsigned`、`macos=unsigned`、`macos_notarized=not_configured`、`linux=unsigned`、`fully_signed=false`（仓库未配置签名 secrets，符合预期；未启用 `--require-signed`）。注意：本次签名状态中的 `unsigned` 指无 Developer ID / Authenticode / GPG 证书签名，macOS `.app` 二进制本身有 ad-hoc codesign（`CODESIGN=ok`），`.dmg`/`.pkg` 未公证。
  - 边界说明：`linux-arm64` job 本次因 QEMU/镜像环境限制按脚本设计 **SKIP** 构建（步骤成功但产物未上传，`download-artifact` `continue-on-error` 兼容），故 Release 未含 Linux arm64 安装包；Android / iOS 的 tag run（`52526182513` / `52526182502`）为非发布资产附加验证，不计入桌面 Release 门禁。

## 明确不纳入（维护者 2026-12-27 决策）

- [ ] 真机验证（V-1）：当前无真机，macOS/Linux/iOS 真机行为验收暂缓（以 CI 模拟器 + 编译对齐为边界，不虚标）。
- [ ] 第三方独立安全审计（R-7）：需外部委托，保持开放披露。
- [ ] 社区 / 多语言 / 插件市场 / 商业支持：按约定忽略（社区生态类）。
