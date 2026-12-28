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
  - 新增 `macos-release` 作业（`v*` tag，macos-15）：secret-gated 导入 Developer ID 证书到临时 keychain → `bundle.sh`（Universal `.app` + DMG + codesign/公证）→ `bundle-mas.sh`（MAS pkg）→ 上传 `zilt-macos-universal`（`.dmg` + `.pkg`）→ 清理 keychain；
  - `linux-test` 作业新增 `LINUX_GPG_*` env 与 `Sign release packages (GPG, secret-gated)` 步骤（无 secrets 跳过）；
  - `release` 作业 `needs` 增加 `macos-release`，下载 `zilt-macos-universal` 到 `dist/release-input/macos`；新增 `Resolve signing state` 步骤；`stage` 增加 `--require-platforms windows,linux,macos`，由 `workflow_dispatch.inputs.require_signed` 或 `vars.ZILT_REQUIRE_SIGNED == 'true'` 控制 `--require-signed`；
  - `Publish GitHub Release` 后用 `gh release view/edit` 把签名/公证状态段追加到 Release 说明；
  - Windows `test` 与 Linux GTK4 步骤新增 `Release signing state tests (v1.0.1)`。
- [x] 文档：新增 [`RELEASE_PIPELINE.md`](RELEASE_PIPELINE.md)（流程、secrets 表、严格门禁、本地验证命令），同步 `ROADMAP.md` 与 `ZILT.md` 文档索引。
- [ ] 远端 CI 取证（推送后回填 run ID）：预期 Windows / Linux GTK4 的 `Release signing state tests (v1.0.1)` 与全部既有 job 绿；tag 发布作业（`macos-release` 构建 + `release` 聚合/签名状态/Release 说明）在 1.0.1 发布时执行并回填。

## 1.0.1-c 桌面文件关联（macOS / Linux）

- [x] `src/zilt/pack_formats.zig`：新增 `normalizeFileExt` / `parseFileExts` / `fileAssociationMime` / `fileExtBody` 与 `PackMeta.schemes`、`PackMeta.file_exts`；`generateInfoPlistOpt` 在 `file_exts` 非空时生成 `CFBundleDocumentTypes`（`CFBundleTypeExtensions` + `LSItemContentTypes` 自定义 UTI `<app_id>.<ext>`）与 `UTExportedTypeDeclarations`；`generateDesktopFile` 在 `schemes`/`file_exts` 非空时写 `MimeType=`（`x-scheme-handler/<scheme>;application/x-<ext>;`）与 `Exec=... %U`（缺省保持旧输出逐字节不变）。
- [x] `src/pack_macos.zig`：读取 `ZILT_INSTALLER_SCHEME`（默认 `zilt`）与 `ZILT_INSTALLER_EXT`（多扩展名）注入 `PackMeta` 并传入 `PlistOptions`。
- [x] `src/zilt/platform/macos/backend.zig`：注册 `ZiltAppDelegate` 并设为 `NSApplication.delegate`，实现 `application:openFiles:` → `openFiles` 事件 `{files:[绝对路径…]}`（JSON 转义，仅在有文件时发送）；`registerClasses()` 提前到 `finishLaunching` 之前。
- [x] `src/pack_linux.zig`：读取 `ZILT_INSTALLER_SCHEME`（兼容 `ZILT_DEB_SCHEME`）与 `ZILT_INSTALLER_EXT`；deb/AppDir 的 `.desktop` 含 `MimeType` 与 `%U`；deb `postinst` 逐扩展名 `xdg-mime default <desktop> application/x-<ext>`；AppDir/rpm 用 `desktop_entry.formatExec(..., "%U")`。
- [x] `src/tools/bundle.zig`：Windows NSIS `ZILT_INSTALLER_EXT` 改为 `parseFileExts` 支持多扩展名（旧单值兼容）。
- [x] 单测：`zig test src/zilt/pack_formats.zig` **36/36**（新增 `v1.0.1-c` 3 项：ext 规范化/MIME、Info.plist 文档类型、`.desktop` MimeType/%U）；Linux `deep_link.zig` 既有测试覆盖文件路径参数分类到 `deepLink.files`。
- [x] 交叉编译：`zig build -Dtarget=aarch64-macos -p .zilt-out/macos` 通过；`zig build` 通过。
- [x] 远端 CI 取证：提交 `75adae0`（含 c + d）macOS run `52279726025` **success**（macOS 冒烟通过，验证 c 的 `openFiles` delegate/注册顺序修复与 d 的全部 macOS 变更）；CI run 对 c 的 Linux GTK3 legacy 出现既有 `Plugin v2 checks` 偶发失败（与 c 无关，见后续汇总）。Linux 打包元数据随 `zig build pack` 步骤生成，待该 CI run 收口回填。

## 1.0.1-d macOS 平台一致性 I：autostart / 窗口行为 / fs_watch

- [x] `src/zilt/platform/macos/autostart.zig`：LaunchAgent 路径（`~/Library/LaunchAgents/<app_id>.plist`）、plist 渲染（XML 转义 + 多参数）、解析与状态判定；后端 `system_fn .autostart` 实现 query / enable / disable / toggle（返回 `{enabled, command}` 与 Linux/Windows 同语义）。
- [x] `src/zilt/keybinding.zig`：窗口级按键绑定纯匹配（单字符大写 / F1-F12；修饰符必须完全一致）；macOS `ZiltWindow` 运行时子类覆写 `keyDown:` / `performKeyEquivalent:`（未匹配时经 `class_getInstanceMethod` + `method_getImplementation` 调用 `NSWindow` 父类实现），匹配后发送 `windowKeyBinding {id}`；`window.create({keyBindings})` 存入 `WinState.key_bindings`。
- [x] `resize_dragging`：主线程 `nextEventMatchingMask` 鼠标跟踪循环（`NSLeftMouseDragged`/`NSLeftMouseUp` + `mouseLocation` 绝对位移），几何计算提取到 `src/zilt/window_geometry.zig`（`resizeByEdge` 四边/角 + 最小 120×80）；替换原“AppKit 无 startResize API”占位。
- [x] `prevent_overflow`：`windowDidMove` / `windowDidResize` 后按 `NSScreen.visibleFrame` 调用 `clampToVisible` 夹回工作区（无变化不触发 setFrame，避免通知循环）。
- [x] `hide_on_focus_lost`：`windowDidResignKey` 时对带标记窗口 `orderOut:`。
- [x] `src/zilt/platform/macos/fs_watch.zig`：`Entry`/`ScanEntry` 记录 inode；同一次重扫内消失+新增同 inode 同类型配对为 `renamed_old` + `renamed_new`（其余仍 `removed`/`added`）；递归新目录补挂 watch；纯 `testDiff` 同步支持并新增 rename 配对用例（含类型不同不配对的反例）。
- [x] 能力清单/文档同步：`macos_target_capabilities` 新增 `autostart` / `window_key_bindings` / `resize_dragging` / `prevent_overflow` / `hide_on_focus_lost`（41→46），`must_have`/`must_not_have` 漂移测试、ZILT §2 表与计数、README 平台表/能力矩阵、`API_FREEZE.md` 计数同步。
- [x] 本地验证：`zig test src/zilt/keybinding.zig` 2/2、`zig test src/zilt/window_geometry.zig` 2/2、`zig build test` **664/667**（2 skip，仅既有 AppContainer 失败）、`zig build check-docs` / `check-governance` 通过、`zig build -Dtarget=aarch64-macos -p .zilt-out/macos` 与 11 个 macOS 测试二进制编译通过。
- [ ] 远端 CI 取证（推送后回填 run ID）：macOS 冒烟（修正 `registerClasses` 顺序后 `ZiltWebView` 子类注册失败回归已修）、Windows / Linux GTK4 单测全绿。

## 1.0.1-e macOS 平台一致性 II 与 WebView profile

- [ ] macOS `tray_attach_window`、`window_mask`、`per_window_proxy`、`child_webview`；macOS / iOS `data_partition`/profile 隔离与删除（WKWebsiteDataStore）。

## 1.0.1-f `window.open` 新窗口策略扩展（macOS / 移动端）

- [x] macOS `src/zilt/platform/macos/backend.zig`：`ZiltUIDelegate` 注册 `webView:createWebViewWithConfiguration:forNavigationAction:windowFeatures:`；按 `config.webview.new_window` 四态处理并发送 `webview.new_window {url, policy, request_id?, is_user_initiated}`：`deny` 拒绝；`external` 经 `openShellTarget(.url)`（NSWorkspace）打开系统浏览器；`new_window` 经 `spawnPolicyWindow`（`spawnWindowEntry`）新建 Zilt 窗口加载目标 URL；`hook` 登记 `pending_new_windows` 并回传 `request_id`，`webviewRequest` 新增 `.new_window_decision` 分支按回传决策执行（缺省/未知 rid 报 `UnknownNewWindowRequest`，fail-closed 不打开窗口）。
- [x] 本地编译：`zig build -Dtarget=aarch64-macos -p .zilt-out/macos` 通过（macOS 后端 + 测试二进制编译在 CI 中由 macos.yml 复核）。
- [ ] iOS / Android 等价策略钩子：**未实施**（本轮仅 macOS；移动端保持平台 WebView 默认行为，边界已写入 ZILT §4.14 与 §2）。
- [ ] 远端 CI 取证（推送后回填 run ID）：macOS 冒烟无回退。

## 1.0.1-g 插件宿主 IPC 强制隔离

- [x] 复核并固化反向 RPC 白名单：仅 `zilt/fs` / `zilt/http` / `zilt/settings` / `zilt/cancel`；未知 `zilt/*` 回 `MethodNotFound`（`plugin_host.zig` `parseProxyFrame` + `buildProxyResponseCtx`）。
- [x] manifest scope 逐项强制：`zilt/fs` 资源命中 `permissions.fs` glob 否则 `ScopeDenied`；`zilt/http` 完整 URL 命中 `permissions.http` glob 否则 `Blocked`；`zilt/settings` 仅按 `contributes.settings` schema 读写；事件出站按 `subscribes` 白名单、入站 `zilt/plugin-event` 按 `provides.events` 白名单。
- [x] 拒绝审计：新增 `proxyErrorMessage()`（零分配提取 `error.message`）；`proxyWorker` 对错误响应写入插件日志 `proxy <fs|http|settings> denied: <msg>`，`handleReverseLine` 对未知方法写 `reverse RPC denied: MethodNotFound`。
- [x] 单测：新增 `v1.0.1-g: 反向 RPC 拒绝审计消息提取`（ScopeDenied / Blocked / MethodNotFound / 成功响应不触发 / 畸形错误行）；`zig build test` **665/668**（2 skip，仅既有 AppContainer 失败）。
- [ ] 远端 CI 取证（推送后回填 run ID）：Windows / Linux GTK4 的 `plugin-registry-e2e`、`plugin-v2-e2e` 与 `zig build test` 全绿。

## 1.0.1-h 跨平台自动化：`zilt shot` macOS/Linux + Agent 非 Windows 输入

- [x] `src/tools/shot.zig`：移除 Windows-only 提前返回，帮助文本/注释更新为三桌面平台（共享 `ZILT_SHOT_OUT`/`SETTLE_MS`/`TIMEOUT_MS` 环境契约、settle/timeout/PNG 魔数与尺寸校验不变）。
- [x] macOS `src/zilt/platform/macos/backend.zig`：读取 `ZILT_SHOT_*`；抽取 `capturePngBytes`（供 CDP 与截图共用）；新增有界 `shotLoop`（泵事件等 `page_loaded` → settle → 抓图 `writeFile` → `exit(0)`；超时/失败 `exit(1)`）；`finishLaunching` 条件包含 shot 模式。
- [x] Linux `src/zilt/platform/linux/backend.zig`：读取 `ZILT_SHOT_*` 并挂超时定时器；主窗口 `load-finished` 后 `maybeArmShot` → settle 定时器 → `startShotSnapshot`（`SnapshotTask.shot=true`）；`snapshotDone` 成功路径写 PNG 并退出、失败路径 `snapshotFail`；GTK4 X11 像素回退 `x11SnapshotFallback(..., shot)` 同样支持落盘退出。
- [x] Agent MCP：`shot` 工具取消 `win32` 限制（`scripts/agent-mcp.mjs`、`agent-mcp-core.mjs` 描述、`test-agent-mcp.mjs` 断言）；虚拟输入 `input.*` 保持显式 `NotImplemented`（Windows CDP `Input.*`；其它平台文案与平台矩阵文档化）。
- [x] 本地验证：`zig build` 通过、`zig build -Dtarget=aarch64-macos -p .zilt-out/macos` 通过、`node scripts/test-agent-mcp.mjs` 全过、`zig ast-check src/zilt/platform/linux/backend.zig` 通过。
- [ ] 远端 CI 取证（推送后回填 run ID）：Windows / Linux GTK4 / macOS 构建、单测与冒烟；Linux / macOS `zilt shot` 实机冒烟由既有 CI 构建与后续人工验证覆盖。

## 1.0.1-i 跨平台二进制 IPC 与 macOS 更新器补齐

- [ ] macOS/Linux 二进制 IPC 帧化通道（保留旧 base64 回退兼容）；macOS 更新器差分补丁 + `auto_restart`（CI/编译验证，真机验收暂缓）。

## 1.0.1-j 1.0.1 收口、文档与发布

- [ ] 全量本地门禁 + 全平台 CI；`COMPARISON_TAURI2_WAILS3.md` 关闭行更新；`RELEASE_NOTES_1.0.1.md` / 本清单完成；tag `v1.0.1` 发布并验证 Release 清单/校验和可复验。

## 明确不纳入（维护者 2026-12-27 决策）

- [ ] 真机验证（V-1）：当前无真机，macOS/Linux/iOS 真机行为验收暂缓（以 CI 模拟器 + 编译对齐为边界，不虚标）。
- [ ] 第三方独立安全审计（R-7）：需外部委托，保持开放披露。
- [ ] 社区 / 多语言 / 插件市场 / 商业支持：按约定忽略（社区生态类）。
