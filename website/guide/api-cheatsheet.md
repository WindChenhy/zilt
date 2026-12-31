# API 速查与配置手册

这一页是「查名字」用的：`window.zilt` 顶层 API 索引、`Config` 常用字段、CLI 子命令、ACL/Scope 语法、WML 属性与事件清单。每个 API 的完整参数与可运行示例都在对应指南里（表中已标出跳转）。

::: info 版本口径
本页对照 **Zilt 1.0.1** 源码与 [API 冻结清单](https://github.com/WindChenhy/zilt/blob/main/docs/API_FREEZE.md)（1.x 内不删除、不改名、不改变既有语义）。更细的参数/返回结构以源码与 TypeScript 绑定为准。
:::

## 1. `window.zilt` 顶层 API 地图（1.0 冻结 46 项）

### 1.1 通信、运行时与生命周期

| API | 要点 / 常用方法 | 详解 |
|---|---|---|
| `invoke(method, args)` | 调后端命令或内置能力，返回 Promise；参数键名保持 `snake_case` | [命令与前后端 IPC](/guide/commands-ipc) |
| `emit(name, payload)` | 前端 → 后端事件（fire-and-forget），后端在 `events.zig` 接收 | [命令与前后端 IPC §3](/guide/commands-ipc) |
| `on(name, cb)` | 订阅后端事件，返回取消订阅函数 `off()` | [命令与前后端 IPC §3](/guide/commands-ipc) |
| `channel.create(opts)` | 流式通道 `{ id, send, close }`，支持 `maxInFlight` 背压与二进制帧 | [命令与前后端 IPC §4](/guide/commands-ipc) |
| `commands.metadata()` | 运行时命令元数据（与 TS codegen 同源；不确定内置路由名时查这里） | [命令与前后端 IPC §2](/guide/commands-ipc) |
| `app.quit(code?)` / `app.restart()` | 退出 / 重启应用 | — |
| `eval(script)` | 在当前 WebView 执行 JS 并返回结果 | [移动端、MCP 与调试](/guide/mobile-mcp-agent) |
| `version` | 运行时版本字符串（属性，不是函数） | — |
| `log(level, msg)` | 把前端日志写进框架日志 | [移动端、MCP 与调试](/guide/mobile-mcp-agent) |
| `startDragging()` / `drag.start(files)` | 拖拽窗口 / 拖出文件 | — |
| `binary.request(size)` | 请求共享二进制缓冲区（Windows 为 SharedBuffer） | — |
| `services.{list,status,start,stop}` | headless/server 服务会话管理 | — |
| `inspector.*` | 页内元素检查器（`open/close/active/report/inspect/pick`） | [移动端、MCP 与调试](/guide/mobile-mcp-agent) |
| `wml.*` | 声明式 HTML 绑定控制（`window.zilt.wml.enable()`） | [命令与前后端 IPC §6](/guide/commands-ipc) |

### 1.2 窗口与 WebView

| API | 主要方法（长列表为分组提示，完整签名见指南） | 详解 |
|---|---|---|
| `window.*` | `create(opts)`、`list()`、`state(id?)`、`close/show/hide/focus/destroy(id?)`、`minimize/maximize/restore/toggleMaximize/center(id?)`、`fullscreen(enabled,id?)`、`fullscreenOnMonitor(index,id?)`、`setSimpleFullscreen(enabled,id?)`、`setSize/setPosition/setTitle/setIcon/setScreen(id?)`、`setMinMax/setTheme/setButtonState(opts,id?)`、`setDecorations/setResizable/setAlwaysOnTop/alwaysOnTop/setAlwaysOnBottom/skipTaskbar/setAllWorkspaces/setShadow/setFocusable/setEnabled/setContentProtected/setIgnoreCursorEvents/setCursor/setCursorVisible/setCursorGrab/setCursorPosition(id?)`、`startDragging/startResizeDragging(id?)`、`reparent(newParentId,id?)` | [多窗口与子 WebView](/guide/windows-webviews) |
| `webview.*` | `reload/stop/back/forward/history`、`zoom/getZoom`、`devtools/closeDevtools/getDevtoolsState`、`loadHTML`、`print`、`printToPdf`（Win）、`setUserAgent`、`clearStorage/getCookies/clearCookies`、`find`、`onNewWindow(handler)`、`cdp/captureScreenshot/setExtraHeaders`（Win）、`cancelDownload/settingsProbe` | [多窗口与子 WebView](/guide/windows-webviews) |
| `webviews.*` | `create`、`remove`、`navigate`、`setBounds`、`focus`、`list`、`reparent`、`setUserAgent`、`setBrowserAccelerators`、`cdp`、`eval`（子 WebView，桌面三端） | [多窗口与子 WebView §5](/guide/windows-webviews) |
| `windowState.*` | `get()`、`save()`（窗口状态持久化） | [多窗口与子 WebView](/guide/windows-webviews) |

### 1.3 数据、网络与系统集成

| API | 主要方法 | 详解 |
|---|---|---|
| `store.*` | `get(key)`、`set(key, value)`（值会转字符串）、`remove(key)`、`keys()`、`all()` | [数据存储、文件与网络 §1](/guide/data-storage-network) |
| `fs.*` | `read/write/append/exists/remove/mkdir/removeDir/readDir/stat/rename/copy/roots`、`watch/unwatch`、`readStream`（默认 scope=`appData`，需 ACL scope） | [数据存储、文件与网络 §2](/guide/data-storage-network) |
| `sql.*` | `query(db, sql, params?, engine?)`、`execute(...)`、`migrate(db, version, statements, engine?)`（`sqlite` 默认，可切 `mysql` / `postgresql`） | [数据存储、文件与网络 §3](/guide/data-storage-network) |
| `http.*` | `request(opts)`、`stream(opts, onChunk)`、`upload(opts)`、`uploadResumable(opts)` | [数据存储、文件与网络 §4](/guide/data-storage-network) |
| `ws.*` | `connect(url, opts?)` → id、`send(id, data)`、`close(id, code?, reason?)`、`on(id, cb)` | [数据存储、文件与网络 §5](/guide/data-storage-network) |
| `dialog.*` | `openFile`、`pickFiles`、`saveFile`、`pickFolder`、`messageBox`（桌面同步模态；移动端用 `mobile.dialog.*` / `mobile.pick`） | [数据存储、文件与网络 §6](/guide/data-storage-network) |
| `clipboard.*` | `read(format?)`、`writeText(text)`、`writeHtml(html)`、`writeFiles(files)` | [数据存储、文件与网络](/guide/data-storage-network) |
| `notification.*` | `show(opts)`、`update(opts)`、`status()`、`schedule(opts)` | [数据存储、文件与网络 §7](/guide/data-storage-network) |
| `process.*` | `spawn({ id, argv, path? })`、`kill(id, signal?)`、`list()`、`on(id, cb)`（需 `shell:` scope） | [数据存储、文件与网络 §7](/guide/data-storage-network) |
| `system.*` | `info('all'\|'os'\|'monitors')`、`os()`、`monitors()`、`cursorPosition()`、`adminRestart(argv?)` | [数据存储、文件与网络 §7](/guide/data-storage-network) |
| `shell.*` / `opener.*` | `openUrl`、`openPath`、`reveal`（受 `external_links` 策略约束） | [数据存储、文件与网络 §7](/guide/data-storage-network) |
| `autostart.*` | `query()`、`enable(args?)`、`disable()`、`toggle()` | [数据存储、文件与网络 §7](/guide/data-storage-network) |
| `appearance.apply(opts)` | 窗口外观（如 `cornerPreference`） | [数据存储、文件与网络 §7](/guide/data-storage-network) |
| `taskbar.*` | `progress`、`clearProgress`、`overlay`、`clearOverlay`、`tooltip`、`flash`、`badge`、`badgeCount` | [数据存储、文件与网络 §7](/guide/data-storage-network) |
| `path.*` | `join`、`dirname`、`basename`、`extname`、`normalize`（均返回 Promise） | [数据存储、文件与网络 §7](/guide/data-storage-network) |

### 1.4 桌面集成、安全与生态

| API | 主要方法 | 详解 |
|---|---|---|
| `menu.*` | `list()`、`add(opts)`、`set(path, opts)`、`remove(path)`、`popup(x, y)` / `show_menu(x, y)` | [托盘、菜单、快捷键与深链接 §2](/guide/menus-tray-hotkeys) |
| `tray.*` | `setTooltip(text)`、`setIcon(icon)`、`setDarkIcon(icon)`、`setClick(...)` | [托盘、菜单、快捷键与深链接 §1](/guide/menus-tray-hotkeys) |
| `hotkey.*` | `register(id, accel)`、`unregister(id)`、`list()`（全局热键运行时注册） | [托盘、菜单、快捷键与深链接 §3](/guide/menus-tray-hotkeys) |
| `acl.*` | `list()`、`grant(kind, pattern)`、`revoke(kind, pattern)`（运行时授权持久化到 `<appData>/acl.json`） | [安全模型与权限 ACL §3](/guide/security-acl) |
| `plugins.*` | `status()`、`restart(name)`、`settings(name)`、`setSetting(name, key, value)`、`permissions.{list,respond,grant,revoke}` | [插件体系](/guide/plugins) |
| `updater.*` | `info()`、`check()`；更新阶段事件 `updateInfo` / `updateStaged` / `updaterFailed` | [打包、签名与自动更新 §4](/guide/packaging-updates) |

### 1.5 移动端专属（桌面调用返回 `MobileNotAvailable`）

| API | 主要方法 | 详解 |
|---|---|---|
| `mobile.*` | `share`、`haptic`、`pick`、`save`、`pickFolder`、`location`、`biometric.{available,authenticate}`、`dialog.{message,confirm,ask}` | [移动端、MCP 与调试 §1](/guide/mobile-mcp-agent) |
| `barcode.scan(opts)` | 摄像头扫码（返回 Promise） | [移动端、MCP 与调试 §1.4](/guide/mobile-mcp-agent) |
| `nfc.{read,write}` | NFC NDEF 读写（无硬件返回 `NfcUnavailable`） | [移动端、MCP 与调试 §1.4](/guide/mobile-mcp-agent) |
| `push.register(opts)` | APNs / FCM 注册（结果走 `pushNotification` 事件） | [移动端、MCP 与调试 §1.4](/guide/mobile-mcp-agent) |
| `nativePlugins.{list,invoke}` | 调用 iOS / Android 原生侧注册的插件表 | [移动端、MCP 与调试 §1.4](/guide/mobile-mcp-agent) |

## 2. `Config`（`src/main.zig`）常用字段

| 字段 | 说明 | 详解 |
|---|---|---|
| `title` / `width` / `height` / `x` / `y` / `url` | 主窗口标题、初始尺寸与位置、入口 URL（内嵌资产默认 `https://zilt.app/index.html`） | [多窗口与子 WebView §1](/guide/windows-webviews) |
| `resizable` / `decorations` / `titlebar_overlay` | 可缩放、原生边框、覆盖式标题栏（客户区铺满 + `data-zilt-drag-region`） | [多窗口与子 WebView](/guide/windows-webviews) |
| `transparent` / `vibrancy`（macOS）/ `background_color` | 透明背景、毛玻璃材质、WebView 默认背景色（`0xRRGGBB`） | [多窗口与子 WebView](/guide/windows-webviews) |
| `always_on_top` / `skip_taskbar` / `min_width` / `min_height` / `max_width` / `max_height` | 置顶、隐藏任务栏、尺寸上下限 | [多窗口与子 WebView](/guide/windows-webviews) |
| `close_requested_event` | 点击关闭时先发 `windowCloseRequested`，前端确认后再关闭 | [多窗口与子 WebView §4](/guide/windows-webviews) |
| `state_key` / `persist_window_state` | 按 `label` 持久化窗口位置/尺寸/最大化/全屏 | [多窗口与子 WebView](/guide/windows-webviews) |
| `icon` | 窗口/托盘/可执行文件默认图标路径（`null` = 内置图标） | [快速开始 §3.1](/guide/getting-started) |
| `tray` / `close_to_tray` | 托盘（`tooltip` / `icon` / `menu` / `attach_window`）、关闭时缩到托盘 | [托盘、菜单、快捷键与深链接 §1](/guide/menus-tray-hotkeys) |
| `menu` / `hotkeys` | 原生菜单栏树（`MenuItem`）、编译期静态全局热键 | [托盘、菜单、快捷键与深链接 §2–3](/guide/menus-tray-hotkeys) |
| `deep_link` / `single_instance` / `single_instance_key` | 协议与文件关联（`scheme` / `file_ext` / `register`）、单实例保护与 HMAC 密封密钥 | [托盘、菜单、快捷键与深链接 §4–5](/guide/menus-tray-hotkeys) |
| `security` | `csp` / `headers` / `navigation_origins` / `external_links` / `capabilities` / `deny_commands` / `deny_events` / `freeze_prototype` 等 | [安全模型与权限 ACL §2](/guide/security-acl) |
| `isolation` | Isolation Pattern（`{ .key_hex = "<64 hex>" }`） | [安全模型与权限 ACL §4](/guide/security-acl) |
| `plugins` / `plugin_sandbox` / `plugin_permissions` | 插件来源列表、沙箱策略（`.auto` / `.strict` / `.off`）、权限策略（`.allow` / `.prompt` / `.deny`） | [插件体系](/guide/plugins) |
| `update` | `manifest_url` / `public_key_hex` / `current_version` / `exe_name` / `channel` / `github_repo` / `auto_restart` / `check_interval_min` | [打包、签名与自动更新 §3](/guide/packaging-updates) |
| `store_encrypted` | 加密 `store`（Windows DPAPI；Linux 明文落盘的边界见数据指南） | [数据存储、文件与网络 §1](/guide/data-storage-network) |

> Flavor 覆盖：`zilt.dev.json` / `zilt.beta.json` / `zilt.prod.json` 与 `zilt.config.json` 的 `flavors` 可在构建期覆盖 `app_name` / `app_id` / `update_channel` / `window` / `security`，通过 `zig build -Dflavor=prod` 或 `zilt build --flavor prod` 选择（见 [快速开始 §3.2](/guide/getting-started)）。

## 3. CLI 子命令速查（1.0 冻结 14 项）

| 子命令 | 一行说明 |
|---|---|
| `version` | 打印版本 |
| `help` | 帮助（`-h` / `--help`） |
| `doctor` | 环境自检；`--json` 机器可读；`--gtk=gtk3` 检查 GTK3 legacy |
| `info` | 打印当前项目配置摘要 |
| `new <dir> [-t 模板] [-n 名称]` | 生成自包含项目；`--list` 列出全部模板（需在框架仓库根目录执行） |
| `build [--flavor dev\|beta\|prod] [--config extra.json]` | 等价于 `zig build`，透传 flavor/配置与构建参数 |
| `upgrade [dir]` | 升级项目内 vendored 框架；`--check` 只报告差异；`--framework-root <路径>` 指定源 |
| `icon <in.png> [-o out.ico] [--sizes 16,32,48,256]` | PNG 转多尺寸 `.ico` |
| `shot [app] [-o out.png] [--settle ms] [--timeout ms]` | 启动应用并截图（Windows / macOS / Linux 桌面） |
| `mcp [app]` | 以 MCP stdio 启动应用（`zilt mcp agent` 为 Agent 子模式） |
| `plugin ...` | 插件脚手架 / 管理（`zilt plugin new ...`、`publish`、`registry ...`） |
| `mobile ...` | 移动端壳工程与构建：`mobile init/doctor/build/run`（`--platform ios\|android`） |
| `npm-pack` | 打包 `@zilt/runtime` npm 包 |
| `self-update` | CLI 自更新（`--manifest --pubkey [--github] [--channel]`） |

## 4. ACL 与 Scope 速查

### 4.1 `Capability` 字段（`src/app_config.zig` 的 `security.capabilities`）

| 字段 | 含义 |
|---|---|
| `name` | capability 名称（便于排查） |
| `windows` | 作用的窗口 `label` 列表（主窗口默认 `"main"`） |
| `local` | 是否作用于本地应用来源（默认 `true`） |
| `remote_origins` | 额外放行的远程 origin |
| `commands` | 允许调用的命令名；自定义命令写函数名，内置能力写底层路由名（`__zilt.store` 等） |
| `events` | 允许前端 `emit` 发出的事件名 |
| `receive_events` | 允许前端 `on` 订阅接收的事件名 |
| `scopes` | 资源级白名单：`fs:` / `http:` / `shell:` |

### 4.2 Scope 语法

| 类别 | 示例 | 说明 |
|---|---|---|
| 文件系统 | `fs:appData/**`、`fs:documents/*.md` | 根目录：`appData` / `appConfig` / `appCache` / `documents` / `downloads` / `desktop` / `pictures` / `videos` / `home` / `temp` / `exe` |
| HTTP | `http:https://api.example.com/*` | 按 URL 前缀通配 |
| 子进程 | `shell:git` | 按可执行程序名/模式 |

只要任一 capability 声明了非空 `scopes`，或存在运行时授权，`fs` / `http` / `shell` 访问就进入 scope 强制模式；编译期 `scopes` 与运行时 `acl.grant` 取并集；`deny_commands` / `deny_events` 优先级高于一切授权。

## 5. WML 声明式属性（6 项，`docs/WML.md`）

| 属性 | 作用 |
|---|---|
| `data-zilt-wml` | 在 `<html>` 上启用 WML（等价 `window.zilt.wml.enable()`） |
| `data-zilt-event="myEvent"` | 点击时 `emit('myEvent', { id, value, checked })` |
| `data-zilt-window="close"` | 窗口动作：`close / minimize / maximize / restore / center / hide / show / focus / unmaximize / toggleMaximize / fullscreen / unfullscreen` |
| `data-zilt-target-window="2"` | 指定 `data-zilt-window` 的目标窗口数字 id |
| `data-zilt-openurl="https://..."` | 调 `shell.openUrl`（受 `external_links` 策略约束） |
| `data-zilt-confirm="确定执行吗？"` | 先弹原生确认框，取消则整组动作不执行 |

执行顺序固定：**confirm → event → openurl → window**；事件委托分发，动态插入的 DOM 自动生效。

## 6. 常用事件清单

订阅方式：`window.zilt.on(name, cb)`（返回取消函数）；接收需在 capability 的 `receive_events` 白名单放行。

| 分类 | 事件名（payload 见对应指南） |
|---|---|
| 菜单 / 托盘 / 热键 / 深链 | `menu`、`trayClick`、`trayHover`、`trayMenu`、`hotkey`、`deepLink` |
| 窗口 | `windowCloseRequested`、`windowFocus`、`windowBlur`、`windowMoved`、`windowResized`、`windowDestroyed`、`windowThemeChanged`、`windowScaleFactorChanged`、`windowKeyBinding` |
| 数据 / 网络 | `fsEvent`、`fsChunk`、`httpChunk`、`httpUploadProgress`、`wsEvent`、`processEvent`、`dropFiles`、`clipboardChanged` |
| 更新 | `updateInfo`、`updateStaged`、`updaterFailed` |
| WebView | `webview.new_window`、`webviewEval`、`webviewCdp`、`webviewsCdp`、`webviewPdf` |
| 移动端 | `pushNotification`、`mobileDialog`、`mobilePick`、`mobileBarcode`、`mobileNfc`、`mobileLocation`、`mobileBiometric`、`nativePluginResult` |

> 后端发送用 `ctx.emit(name, payload)` / `ctx.emitNull(name)` / `ctx.emitTo(window_id, name, payload)` / `ctx.emitJsonTo(window_id, name, json)`；完整方法见 [命令与前后端 IPC §3](/guide/commands-ipc)。

## 7. 「我想做 X」→ 看哪里

| 我想做…… | 直接用 | 详解 |
|---|---|---|
| 保存用户设置 / 小数据 | `window.zilt.store` | [数据存储 §1](/guide/data-storage-network) |
| 读写文件 / 选文件对话框 | `window.zilt.fs` + `dialog.openFile` / `pickFiles` / `saveFile` | [数据存储 §2、§6](/guide/data-storage-network) |
| 本地数据库 / 事务迁移 | `window.zilt.sql` | [数据存储 §3](/guide/data-storage-network) |
| 调第三方 API / 下载上传 | `window.zilt.http`（原生栈，不受 CORS 限制） | [数据存储 §4](/guide/data-storage-network) |
| 实时通信 | `window.zilt.ws` | [数据存储 §5](/guide/data-storage-network) |
| 无边框标题栏 / 多窗口 / 内嵌网页面板 | `window.create` / `webviews.create` / `data-zilt-drag-region` | [多窗口与子 WebView](/guide/windows-webviews) |
| 托盘图标 / 菜单 / 全局热键 / 深链接 | `Config.tray` / `Config.menu` / `Config.hotkeys` / `Config.deep_link` | [托盘、菜单、快捷键与深链接](/guide/menus-tray-hotkeys) |
| 系统通知 / 任务栏进度 / 开机自启 | `window.zilt.notification` / `taskbar` / `autostart` | [数据存储 §7](/guide/data-storage-network) |
| 权限弹窗 / 运行时授权 | `window.zilt.acl` + `security.capabilities` | [安全模型与权限 ACL](/guide/security-acl) |
| 让 AI Agent 调用应用能力 | 在 `src/commands.zig` 写 `pub fn` → `zilt mcp` | [移动端、MCP 与调试 §2](/guide/mobile-mcp-agent) |
| 调用第三方插件 | `window.zilt.invoke('<插件名>.<命令名>', args)` | [插件体系](/guide/plugins) |
| 自动更新 / 差分补丁 / 回滚 | `Config.update` + 三个更新事件 + `zilt-keygen` / `zilt-sign` / `zilt-diff` | [打包、签名与自动更新](/guide/packaging-updates) |
| 打安装包 | `zig build bundle`（Win）/ `zig build pack`（Linux） | [打包、签名与自动更新 §1](/guide/packaging-updates) |
