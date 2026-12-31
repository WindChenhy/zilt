# 常见问题与故障排查（FAQ）

遇到报错先做两件事：**运行 `zilt doctor`（框架仓库内 `zig build doctor`）看环境自检结果**，再对照本页按阶段排查。如果本页没有覆盖，按最后一节的模板到 [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) 提问。

## 1. 环境与安装

### Q1. `zig build` 报版本不匹配 / 语法错误

Zilt 1.0.1 要求 **Zig 0.17.1**（`build.zig.zon` 的 `minimum_zig_version`）。Zig 0.x 跨 minor 语法不兼容，请先 `zig version` 核对并切换到 0.17.1。

### Q2. Linux 构建报 `pkg-config` 或找不到 GTK / WebKitGTK

默认后端是 **GTK4 + WebKitGTK 6.0**。Debian / Ubuntu 安装：

```sh
sudo apt install pkg-config libgtk-4-dev libwebkitgtk-6.0-dev libx11-dev libxext-dev
```

- 使用 **GTK3 legacy** 时加 `-Dgtk=gtk3`，并安装 `libgtk-3-dev libwebkit2gtk-4.1-dev`；
- 报错信息会直接列出当前缺少的包名（来自 `build.zig` 的 `pkg-config` 探测）；
- Linux 首次构建可能要等 ~1 分钟（构建期 `translate-c` 翻译 GTK 头文件），之后命中缓存，属正常现象。

### Q3. Windows 运行/打包缺 WebView2 或 `makensis`

- 运行需要系统 **WebView2 Runtime**（Win11 自带；Win10 可能需安装）；
- 打 NSIS 安装器需要 `makensis` 在 `PATH` 中（`zilt doctor` 会检查）；
- WebView2 供应模式可通过环境变量控制（`ZILT_WEBVIEW2_MODE`：`download / embed / offline / skip`），详见 [平台能力矩阵](/guide/platform-matrix)。

### Q4. macOS 报缺 SDK / `codesign`，或 `zig build init` 不可用

先执行 `xcode-select --install` 安装命令行工具。macOS 宿主上 `zig build init` 是占位步骤，**请统一用 `zilt new` 创建项目**（见 [快速开始 §2](/guide/getting-started)）。

### Q5. `npm create zilt-app` 返回 404

`create-zilt-app` 目前**尚未发布到 npm registry**。请按 [快速开始 §2](/guide/getting-started) 在 clone 的框架仓库里构建 CLI 后用 `zilt new` 生成项目（或 Windows / Linux 宿主用 `ZILT_INIT_TEMPLATE=... zig build init`）。

## 2. 创建项目与日常开发

### Q6. `zilt new` 报找不到模板 / `SourceMissing`

`zilt new` 会从**当前工作目录**读取 `src/zilt`、`src/tools`、`packages` 与 `templates/`，因此必须在 clone 下来的 **zilt 框架仓库根目录**执行（而不是任意目录）。

### Q7. `zig build run` 打开空白页 / 404 / 前端改动没生效

按顺序检查：

1. **前端产物目录是否正确**：`frontend.dist`（在 `src/project.zig`）必须指向真实构建产物目录。Vite 系模板是 `frontend/dist`（先 `cd frontend && npm install && npm run build`，或 `zig build frontend`）；`vanilla` 模板的 `dist` 就是 `frontend/` 本身；
2. **资产是编译期内嵌的**：改了前端文件后需要重新执行 `zig build run`（或 `zig build frontend` 后再运行）；只刷新窗口不会更新内嵌资源；
3. 构建日志若出现 `[zilt] 前端 dist 遍历失败：资产表为空——先运行 zig build frontend`，说明 `frontend.dist` 目录不存在或路径写错；
4. 如果页面访问了外部 URL 或不在允许列表的来源，检查 `security.navigation_origins` / `external_links`（默认 `.deny`）。

### Q8. `zig build dev` 报错，或 dev server 等待超时

- `zig build dev` 在 Windows / Linux / macOS 三桌面宿主均可用：Windows 由内置 `zilt-dev` 编排，Linux / macOS 由脚手架随项目拷贝的 `scripts/dev.sh`（POSIX）编排（缺少脚本时重新 `zilt new`，或从框架仓库复制 `scripts/dev.sh` 到项目 `scripts/`）；框架仓库自身同样适用；
- `dev` 会启动 `frontend.dev_command`（默认 `npm run dev`）并等待 `frontend.dev_url`（默认 `http://localhost:5173`），超过 `wait_timeout_secs`（默认 90 秒）会超时。端口被占用时改 `dev_url` 或结束占用端口的进程；Linux / macOS 需要 `bash`（macOS 自带；端口探测优先 `/dev/tcp`，不可用时退回 `nc -z`）；
- 前端依赖同源 Cookie / Service Worker 时，设置 `frontend.dev_proxy = true`（反代模式保持应用自身 origin，由后端把应用 scheme 请求转发到 dev server）；
- `vanilla` / `htmx` 模板没有 dev server（`dev_command` / `dev_url` 为 `null`），`zig build dev` 等同于以当前资产直接运行，日常开发用 `zig build run` 即可。

### Q9. 改了 `src/project.zig` 不生效 / 应用名、图标没变

检查是否改在了框架仓库的 `src/project.zig`（要改的是**生成项目根目录**下的 `src/project.zig`），以及是否被 flavor 文件覆盖：`zilt.config.json` 的 `flavors` 与 `zilt.<flavor>.json` 的优先级高于 `project.zig` 基础值。改完重新 `zig build run` / 重新打包。

### Q10. 首次构建很慢、缓存目录很大

`.zig-cache`、`.zilt-cache-assets`、`.zilt-out` 都是构建缓存/产物，可以安全删除后重建（下次会重新编译）。第一次 Linux 构建的 `translate-c` 慢是预期行为。

## 3. IPC、事件与权限

### Q11. `invoke` 报参数缺失 / 拿到 `undefined`

自定义命令的参数键名**不会**自动做 camelCase → snake_case 转换：Zig 结构体字段叫 `file_path`，JS 就必须传 `{ file_path: '...' }`。统一建议 Zig 参数结构体与前端 JSON 都用 `snake_case`。只有 `window.create` 等少数内置 API 做了显式映射（完整映射表见 [多窗口与子 WebView](/guide/windows-webviews)）。

### Q12. 命令返回的字符串乱码或为空

返回的动态字符串/切片必须用 `ctx.allocator` 分配（如 `std.fmt.allocPrint(ctx.allocator, ...)`），不要返回函数栈上的临时缓冲。另外注意：JSON 结构体字段名要与前端读取的键一致。

### Q13. 前端调用报 `PermissionDenied` / 命令被拒绝

Zilt 默认 **fail-closed**：未显式授权的命令、事件收发、资源访问都会被拒绝。逐项检查 `src/app_config.zig` / `src/main.zig` 里的 `security`：

1. `.commands` 是否包含自定义命令名；前端用到的内置能力底层路由名（`__zilt.store` / `__zilt.fs` / `__zilt.window` / `__zilt.dialog` 等）也占 `.commands` 名额——不确定时用 `await window.zilt.commands.metadata()` 查；
2. `.receive_events` 是否包含前端 `on` 订阅的事件（如 `menu`、`hotkey`、`updateInfo`）；
3. 前端 `emit` 给后端的事件是否在 `.events` 白名单且 `events.zig` 有同名 `pub fn`；
4. 文件 / HTTP / 子进程还需要资源级 `scopes`（`fs:documents/**`、`http:https://api.example.com/*`、`shell:git`），或运行时 `window.zilt.acl.grant(...)` 授权；
5. `deny_commands` / `deny_events` 优先级最高，检查是否误配。

### Q14. 事件收不到（`menu` / `hotkey` / `updateInfo` 等）

- 订阅的事件必须在 `.receive_events` 白名单里；
- 后端是 `ctx.emit`（广播）还是 `ctx.emitTo(window_id, ...)`（只发指定窗口）？多窗口时确认目标窗口 `label` / id 是否正确；
- 在页面初始化阶段就注册 `window.zilt.on(...)`；冷启动的 `deepLink` 会在页面导航完成后派发，不会错过；
- 在 Zig 里直接传结构体给 `ctx.emit` 即可，不需要手动序列化；字符串 JSON 用 `ctx.emitJsonTo` 更直白。

### Q15. 页面里 `window.zilt` 是 `undefined`

`window.zilt` 由 Zilt 注入的运行时提供，只有**通过 Zilt 应用加载的页面**（内嵌资产或配置的 `dev_url`）才有。用浏览器直接打开 `frontend/index.html` 或访问其他来源不会注入运行时。开发调试请用应用内 `window.zilt.webview.devtools()` 打开 DevTools。

## 4. 打包、签名与更新

### Q16. 安装包 / 应用被 SmartScreen 或 Gatekeeper 拦截

官方 Release **未配置商业签名证书**：Windows `setup.exe` 未签名；macOS `.app` 是 ad-hoc codesign、未用 Developer ID 签名也未公证。本地验证可右键「更多信息 → 仍要运行」/「仍要打开」；正式分发请配置自己的证书与公证（见 [打包、签名与自动更新 §2](/guide/packaging-updates)）。每个 Release 附件附带 `SHA256SUMS.txt` 与 `release-manifest.json`，可用 `shasum -a 256 -c SHA256SUMS.txt` 校验。

### Q17. 自动更新检查/下载失败，或验签不通过

- 清单 `signature` 必须由与 `Config.update.public_key_hex` 配对的 ed25519 私钥签名（`zilt-keygen` 生成、`zilt-sign` 签名），`sha256` 必须与更新包一致；
- GitHub Releases 模式（`github_repo = "owner/repo"`）读取 Release 附件里名为 **`zilt-manifest.json`** 的资产作为实际清单；
- 前端监听 `updateInfo` / `updateStaged` / `updaterFailed`，其中 `updaterFailed.payload.stage` 会标明 `"check"` / `"download"` / `"stage"` 与具体错误；
- `channel = "beta"` 同时接受 stable 与 beta 清单；"跳过此版本" 记录在 `skipped.json`。

### Q18. 为什么 macOS 更新包不是差分 / 包体大

macOS 整个 `.app` 束做了签名，不能局部替换文件否则破坏签名，所以整束更新采用**全量 staging**；裸可执行文件仍支持差分。Windows / Linux 支持差分补丁 + 健康检查失败自动回滚。

### Q19. 更新后启动失败会回滚吗

会。更新先下载/应用到 staged 暂存区并验证，健康检查失败自动回滚旧版本；`auto_restart` 下 macOS 通过独立 helper 拉起新二进制，新进程非 0 退出则恢复旧版本。

## 5. 平台能力边界

### Q20. 调用 `window.zilt.mobile.*` 返回 `MobileNotAvailable`

`mobile.*`、`barcode`、`nfc`、`push`、`nativePlugins` 等是移动端专属能力，桌面端签署为不可用时会如实报错，不会伪造成功。完整边界见 [平台能力矩阵](/guide/platform-matrix)。

### Q21. CDP / `captureScreenshot` / `printToPdf` 不可用

- `webview.cdp`、`captureScreenshot`、`setExtraHeaders`、`printToPdf` 以及 Agent 虚拟输入 `input.*` **仅 Windows 实装**；
- 跨平台截图请用 CLI 的 `zilt shot`（Windows / macOS / Linux 桌面均已实装，v1.0.1-h）；
- macOS 未支持每窗口代理（`per_window_proxy` 登记为 `must_not_have`）；子 WebView 的 CDP 在 macOS / Linux 返回 `NotSupported`；
- Linux 子 WebView 浏览器加速键仅记录；`ws` 四端可用、`http` 五端可用；macOS 无流式 channel（二进制 IPC 为帧化通道，非零拷贝）。

### Q22. 移动端扫码 / NFC / 推送失败

- `barcode.scan` 无相机或未授权会返回错误；`nfc.read` / `write` 无硬件返回 `NfcUnavailable`；`push.register` 未配置 APNs / FCM 或模拟器会返回明确错误码；
- iOS / Android 已有编译检查与模拟器/emulator CI，但**真机验证整体暂缓**，上架前务必在真机自测。

### Q23. 插件权限被拒 / MCP 返回 `ToolNotAllowed`

- 插件 manifest 里的 `permissions` 只是「申请」：最终受 `Config.plugin_permissions`（`.allow` 默认 / `.prompt` / `.deny`）与用户运行时授权控制，**deny 优先**。第三方插件建议设为 `.prompt`；CI / headless 可用环境变量 `ZILT_PLUGIN_PERMISSIONS` 覆盖；
- `plugin_sandbox = .strict` 在平台沙箱能力不足时会**拒绝装载**插件（`.auto` 为尽力而为）；
- MCP 工具调用受 `tools_allowlist` 工具级白名单约束，名单外的工具返回 `ToolNotAllowed: <名字>`；这属于设计行为，按 [移动端、MCP 与调试](/guide/mobile-mcp-agent) 配置白名单即可。

## 6. 移动端工具链

### Q24. Android 构建失败

需要 **JDK 17 + Android SDK + NDK r27**；先跑 `zilt mobile doctor --platform android` 看缺什么。注意 `zilt mobile build --platform android --release` 产出的是 **AAB（bundleRelease）** 而不是 APK。

### Q25. iOS 模拟器出现 Keychain 断言警告

iOS 模拟器的 ad-hoc 签名无法同时满足 Keychain entitlement 与 taskgated 校验，相关断言已降级为警告而非硬门禁，属已知限制；真机行为以实际设备验证为准。

## 7. 遇到本页没覆盖的问题，怎样最快得到解答

1. 运行 `zilt doctor` / `zilt doctor --json`（或框架仓库内 `zig build doctor`），保存完整输出；
2. 准备：`zig version`、Zilt 版本 / commit、宿主 OS 与目标平台；
3. 给出**最小复现**（最好是一个最小 GitHub 仓库，或精简后的命令 / 配置 / 代码片段）+ 完整报错文本 + 期望 vs 实际；
4. 到 [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) 发帖；解决后记得点 **Mark as answer** 方便后来人。已确认的 Bug 请用 [Issue 表单](https://github.com/WindChenhy/zilt/issues/new/choose) 提交；**安全漏洞严禁公开**，请走 [私有安全公告](https://github.com/WindChenhy/zilt/security/advisories/new)。

> 常用调试手段：`await window.zilt.webview.devtools()` 打开页内 DevTools；`zilt shot <exe> -o shot.png` 截图验证；`window.zilt.log('info', '...')` 与框架日志 `zilt.log` 排障；`zilt info` 打印项目配置摘要。
