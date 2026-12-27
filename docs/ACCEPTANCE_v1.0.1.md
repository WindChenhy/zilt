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
- [ ] 远端 CI 取证（推送后回填 run ID）：预期 Windows / Linux GTK4 的 `Release assets manifest tests (v1.0.1)` 步骤绿、其余既有 job 无回退；tag 发布作业的完整验证在 1.0.1 发布时执行。
- [ ] macOS 资产与签名/公证接入、Linux GPG 签名接入：归入 1.0.1-b（当前 manifest 已预留字段并如实标记未配置/未签名）。

## 1.0.1-b 发布链 II：签名/公证与 macOS 发行接入

- [ ] tag 流水线增加 macOS DMG + MAS pkg 构建（macos runner）；接入 secret-gated macOS `codesign` + `notarytool`、Linux GPG `sign-packages.sh`、Windows Authenticode；签名状态写入 manifest/Release 说明；`--require-signed` 严格门禁。

## 1.0.1-c 桌面文件关联（macOS / Linux）

- [ ] macOS `Info.plist` `CFBundleDocumentTypes` + `openFiles` 事件；Linux `.desktop` `MimeType`/`%U` + 运行时文件参数/打开文件事件；打包产物与事件路由断言。

## 1.0.1-d macOS 平台一致性 I：autostart / 窗口行为 / fs_watch

- [ ] macOS `autostart`（LaunchAgent）、`window_key_bindings`、`resize_dragging`、`prevent_overflow`、`hide_on_focus_lost`；`fs_watch` rename 合成 `renamed_old/renamed_new`；能力清单/文档计数同步。

## 1.0.1-e macOS 平台一致性 II 与 WebView profile

- [ ] macOS `tray_attach_window`、`window_mask`、`per_window_proxy`、`child_webview`；macOS / iOS `data_partition`/profile 隔离与删除（WKWebsiteDataStore）。

## 1.0.1-f `window.open` 新窗口策略扩展（macOS / 移动端）

- [ ] macOS `WKUIDelegate` 四态 + hook（fail-closed 与 Windows/Linux 一致）；iOS/Android 等价策略与能力边界登记。

## 1.0.1-g 插件宿主 IPC 强制隔离

- [ ] 宿主代理仅放行 manifest/lock 声明范围内的反向 RPC（未知 RPC/越权 scope 默认拒绝），事件/命令隔离边界与拒绝审计；负向 E2E 回归。

## 1.0.1-h 跨平台自动化：`zilt shot` macOS/Linux + Agent 非 Windows 输入

- [ ] `zilt shot` macOS/Linux 实装（settle/timeout/PNG 校验一致）；Agent `input.*` 在无 CDP 平台安全 DOM 注入/断言降级或显式 `NotImplemented` 边界；Linux Xvfb / macOS runner 冒烟。

## 1.0.1-i 跨平台二进制 IPC 与 macOS 更新器补齐

- [ ] macOS/Linux 二进制 IPC 帧化通道（保留旧 base64 回退兼容）；macOS 更新器差分补丁 + `auto_restart`（CI/编译验证，真机验收暂缓）。

## 1.0.1-j 1.0.1 收口、文档与发布

- [ ] 全量本地门禁 + 全平台 CI；`COMPARISON_TAURI2_WAILS3.md` 关闭行更新；`RELEASE_NOTES_1.0.1.md` / 本清单完成；tag `v1.0.1` 发布并验证 Release 清单/校验和可复验。

## 明确不纳入（维护者 2026-12-27 决策）

- [ ] 真机验证（V-1）：当前无真机，macOS/Linux/iOS 真机行为验收暂缓（以 CI 模拟器 + 编译对齐为边界，不虚标）。
- [ ] 第三方独立安全审计（R-7）：需外部委托，保持开放披露。
- [ ] 社区 / 多语言 / 插件市场 / 商业支持：按约定忽略（社区生态类）。
