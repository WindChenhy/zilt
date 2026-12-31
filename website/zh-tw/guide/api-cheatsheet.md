# API 速查與設定手冊

這一頁是「查名字」用的：`window.zilt` 頂層 API 索引、`Config` 常用欄位、CLI 子命令、ACL/Scope 語法、WML 屬性與事件清單。每個 API 的完整參數與可執行範例都在對應指南裡（表中已標出跳轉）。

::: info 版本口徑
本頁對照 **Zilt 1.0.1** 原始碼與 [API 凍結清單](https://github.com/WindChenhy/zilt/blob/main/docs/API_FREEZE.md)（1.x 內不刪除、不改名、不改變既有語義）。更細的參數/回傳結構以原始碼與 TypeScript 綁定為準。
:::

## 1. `window.zilt` 頂層 API 地圖（1.0 凍結 46 項）

### 1.1 通訊、執行時與生命週期

| API | 要點 / 常用方法 | 詳解 |
|---|---|---|
| `invoke(method, args)` | 呼叫後端命令或內建能力，回傳 Promise；參數鍵名保持 `snake_case` | [命令與前後端 IPC](/zh-tw/guide/commands-ipc) |
| `emit(name, payload)` | 前端 → 後端事件（fire-and-forget），後端在 `events.zig` 接收 | [命令與前後端 IPC](/zh-tw/guide/commands-ipc) |
| `on(name, cb)` | 訂閱後端事件，回傳取消訂閱函式 `off()` | [命令與前後端 IPC](/zh-tw/guide/commands-ipc) |
| `channel.create(opts)` | 串流通道 `{ id, send, close }`，支援 `maxInFlight` 背壓與二進位訊框 | [命令與前後端 IPC](/zh-tw/guide/commands-ipc) |
| `commands.metadata()` | 執行時命令中繼資料（與 TS codegen 同源；不確定內建路由名時查這裡） | [命令與前後端 IPC](/zh-tw/guide/commands-ipc) |
| `app.quit(code?)` / `app.restart()` | 退出 / 重啟應用 | — |
| `eval(script)` | 在目前 WebView 執行 JS 並回傳結果 | [行動端、MCP 與偵錯](/zh-tw/guide/mobile-mcp-agent) |
| `version` | 執行時版本字串（屬性，不是函式） | — |
| `log(level, msg)` | 把前端日誌寫進框架日誌 | [行動端、MCP 與偵錯](/zh-tw/guide/mobile-mcp-agent) |
| `startDragging()` / `drag.start(files)` | 拖曳視窗 / 拖出檔案 | — |
| `binary.request(size)` | 請求共享二進位緩衝區（Windows 為 SharedBuffer） | — |
| `services.{list,status,start,stop}` | headless/server 服務工作階段管理 | — |
| `inspector.*` | 頁內元素檢查器（`open/close/active/report/inspect/pick`） | [行動端、MCP 與偵錯](/zh-tw/guide/mobile-mcp-agent) |
| `wml.*` | 宣告式 HTML 綁定控制（`window.zilt.wml.enable()`） | [命令與前後端 IPC](/zh-tw/guide/commands-ipc) |

### 1.2 視窗與 WebView

| API | 主要方法（長列表為分組提示，完整簽名見指南） | 詳解 |
|---|---|---|
| `window.*` | `create(opts)`、`list()`、`state(id?)`、`close/show/hide/focus/destroy(id?)`、`minimize/maximize/restore/toggleMaximize/center(id?)`、`fullscreen(enabled,id?)`、`fullscreenOnMonitor(index,id?)`、`setSimpleFullscreen(enabled,id?)`、`setSize/setPosition/setTitle/setIcon/setScreen(id?)`、`setMinMax/setTheme/setButtonState(opts,id?)`、`setDecorations/setResizable/setAlwaysOnTop/alwaysOnTop/setAlwaysOnBottom/skipTaskbar/setAllWorkspaces/setShadow/setFocusable/setEnabled/setContentProtected/setIgnoreCursorEvents/setCursor/setCursorVisible/setCursorGrab/setCursorPosition(id?)`、`startDragging/startResizeDragging(id?)`、`reparent(newParentId,id?)` | [多視窗與子 WebView](/zh-tw/guide/windows-webviews) |
| `webview.*` | `reload/stop/back/forward/history`、`zoom/getZoom`、`devtools/closeDevtools/getDevtoolsState`、`loadHTML`、`print`、`printToPdf`（Win）、`setUserAgent`、`clearStorage/getCookies/clearCookies`、`find`、`onNewWindow(handler)`、`cdp/captureScreenshot/setExtraHeaders`（Win）、`cancelDownload/settingsProbe` | [多視窗與子 WebView](/zh-tw/guide/windows-webviews) |
| `webviews.*` | `create`、`remove`、`navigate`、`setBounds`、`focus`、`list`、`reparent`、`setUserAgent`、`setBrowserAccelerators`、`cdp`、`eval`（子 WebView，桌面三端） | [多視窗與子 WebView](/zh-tw/guide/windows-webviews) |
| `windowState.*` | `get()`、`save()`（視窗狀態持久化） | [多視窗與子 WebView](/zh-tw/guide/windows-webviews) |

### 1.3 資料、網路與系統整合

| API | 主要方法 | 詳解 |
|---|---|---|
| `store.*` | `get(key)`、`set(key, value)`（值會轉字串）、`remove(key)`、`keys()`、`all()` | [資料儲存、檔案與網路](/zh-tw/guide/data-storage-network) |
| `fs.*` | `read/write/append/exists/remove/mkdir/removeDir/readDir/stat/rename/copy/roots`、`watch/unwatch`、`readStream`（預設 scope=`appData`，需 ACL scope） | [資料儲存、檔案與網路](/zh-tw/guide/data-storage-network) |
| `sql.*` | `query(db, sql, params?, engine?)`、`execute(...)`、`migrate(db, version, statements, engine?)`（`sqlite` 預設，可切 `mysql` / `postgresql`） | [資料儲存、檔案與網路](/zh-tw/guide/data-storage-network) |
| `http.*` | `request(opts)`、`stream(opts, onChunk)`、`upload(opts)`、`uploadResumable(opts)` | [資料儲存、檔案與網路](/zh-tw/guide/data-storage-network) |
| `ws.*` | `connect(url, opts?)` → id、`send(id, data)`、`close(id, code?, reason?)`、`on(id, cb)` | [資料儲存、檔案與網路](/zh-tw/guide/data-storage-network) |
| `dialog.*` | `openFile`、`pickFiles`、`saveFile`、`pickFolder`、`messageBox`（桌面同步模態；行動端用 `mobile.dialog.*` / `mobile.pick`） | [資料儲存、檔案與網路](/zh-tw/guide/data-storage-network) |
| `clipboard.*` | `read(format?)`、`writeText(text)`、`writeHtml(html)`、`writeFiles(files)` | [資料儲存、檔案與網路](/zh-tw/guide/data-storage-network) |
| `notification.*` | `show(opts)`、`update(opts)`、`status()`、`schedule(opts)` | [資料儲存、檔案與網路](/zh-tw/guide/data-storage-network) |
| `process.*` | `spawn({ id, argv, path? })`、`kill(id, signal?)`、`list()`、`on(id, cb)`（需 `shell:` scope） | [資料儲存、檔案與網路](/zh-tw/guide/data-storage-network) |
| `system.*` | `info('all'\|'os'\|'monitors')`、`os()`、`monitors()`、`cursorPosition()`、`adminRestart(argv?)` | [資料儲存、檔案與網路](/zh-tw/guide/data-storage-network) |
| `shell.*` / `opener.*` | `openUrl`、`openPath`、`reveal`（受 `external_links` 策略約束） | [資料儲存、檔案與網路](/zh-tw/guide/data-storage-network) |
| `autostart.*` | `query()`、`enable(args?)`、`disable()`、`toggle()` | [資料儲存、檔案與網路](/zh-tw/guide/data-storage-network) |
| `appearance.apply(opts)` | 視窗外觀（如 `cornerPreference`） | [資料儲存、檔案與網路](/zh-tw/guide/data-storage-network) |
| `taskbar.*` | `progress`、`clearProgress`、`overlay`、`clearOverlay`、`tooltip`、`flash`、`badge`、`badgeCount` | [資料儲存、檔案與網路](/zh-tw/guide/data-storage-network) |
| `path.*` | `join`、`dirname`、`basename`、`extname`、`normalize`（均回傳 Promise） | [資料儲存、檔案與網路](/zh-tw/guide/data-storage-network) |

### 1.4 桌面整合、安全與生態

| API | 主要方法 | 詳解 |
|---|---|---|
| `menu.*` | `list()`、`add(opts)`、`set(path, opts)`、`remove(path)`、`popup(x, y)` / `show_menu(x, y)` | [托盤、選單、快捷鍵與深連結](/zh-tw/guide/menus-tray-hotkeys) |
| `tray.*` | `setTooltip(text)`、`setIcon(icon)`、`setDarkIcon(icon)`、`setClick(...)` | [托盤、選單、快捷鍵與深連結](/zh-tw/guide/menus-tray-hotkeys) |
| `hotkey.*` | `register(id, accel)`、`unregister(id)`、`list()`（全域熱鍵執行時註冊） | [托盤、選單、快捷鍵與深連結](/zh-tw/guide/menus-tray-hotkeys) |
| `acl.*` | `list()`、`grant(kind, pattern)`、`revoke(kind, pattern)`（執行時授權持久化到 `<appData>/acl.json`） | [安全模型與權限 ACL](/zh-tw/guide/security-acl) |
| `plugins.*` | `status()`、`restart(name)`、`settings(name)`、`setSetting(name, key, value)`、`permissions.{list,respond,grant,revoke}` | [外掛體系](/zh-tw/guide/plugins) |
| `updater.*` | `info()`、`check()`；更新階段事件 `updateInfo` / `updateStaged` / `updaterFailed` | [打包、簽章與自動更新](/zh-tw/guide/packaging-updates) |

### 1.5 行動端專屬（桌面呼叫回傳 `MobileNotAvailable`）

| API | 主要方法 | 詳解 |
|---|---|---|
| `mobile.*` | `share`、`haptic`、`pick`、`save`、`pickFolder`、`location`、`biometric.{available,authenticate}`、`dialog.{message,confirm,ask}` | [行動端、MCP 與偵錯](/zh-tw/guide/mobile-mcp-agent) |
| `barcode.scan(opts)` | 相機掃碼（回傳 Promise） | [行動端、MCP 與偵錯](/zh-tw/guide/mobile-mcp-agent) |
| `nfc.{read,write}` | NFC NDEF 讀寫（無硬體回傳 `NfcUnavailable`） | [行動端、MCP 與偵錯](/zh-tw/guide/mobile-mcp-agent) |
| `push.register(opts)` | APNs / FCM 註冊（結果走 `pushNotification` 事件） | [行動端、MCP 與偵錯](/zh-tw/guide/mobile-mcp-agent) |
| `nativePlugins.{list,invoke}` | 呼叫 iOS / Android 原生側註冊的外掛表 | [行動端、MCP 與偵錯](/zh-tw/guide/mobile-mcp-agent) |

## 2. `Config`（`src/main.zig`）常用欄位

| 欄位 | 說明 | 詳解 |
|---|---|---|
| `title` / `width` / `height` / `x` / `y` / `url` | 主視窗標題、初始尺寸與位置、進入點 URL（內嵌資產預設 `https://zilt.app/index.html`） | [多視窗與子 WebView](/zh-tw/guide/windows-webviews) |
| `resizable` / `decorations` / `titlebar_overlay` | 可縮放、原生邊框、覆蓋式標題列（客戶區鋪滿 + `data-zilt-drag-region`） | [多視窗與子 WebView](/zh-tw/guide/windows-webviews) |
| `transparent` / `vibrancy`（macOS）/ `background_color` | 透明背景、毛玻璃材質、WebView 預設背景色（`0xRRGGBB`） | [多視窗與子 WebView](/zh-tw/guide/windows-webviews) |
| `always_on_top` / `skip_taskbar` / `min_width` / `min_height` / `max_width` / `max_height` | 置頂、隱藏工作列、尺寸上下限 | [多視窗與子 WebView](/zh-tw/guide/windows-webviews) |
| `close_requested_event` | 點擊關閉時先發 `windowCloseRequested`，前端確認後再關閉 | [多視窗與子 WebView](/zh-tw/guide/windows-webviews) |
| `state_key` / `persist_window_state` | 按 `label` 持久化視窗位置/尺寸/最大化/全螢幕 | [多視窗與子 WebView](/zh-tw/guide/windows-webviews) |
| `icon` | 視窗/托盤/可執行檔預設圖示路徑（`null` = 內建圖示） | [快速開始](/zh-tw/guide/getting-started) |
| `tray` / `close_to_tray` | 托盤（`tooltip` / `icon` / `menu` / `attach_window`）、關閉時縮到托盤 | [托盤、選單、快捷鍵與深連結](/zh-tw/guide/menus-tray-hotkeys) |
| `menu` / `hotkeys` | 原生選單列樹（`MenuItem`）、編譯期靜態全域熱鍵 | [托盤、選單、快捷鍵與深連結](/zh-tw/guide/menus-tray-hotkeys) |
| `deep_link` / `single_instance` / `single_instance_key` | 協定與檔案關聯（`scheme` / `file_ext` / `register`）、單實例保護與 HMAC 密封金鑰 | [托盤、選單、快捷鍵與深連結](/zh-tw/guide/menus-tray-hotkeys) |
| `security` | `csp` / `headers` / `navigation_origins` / `external_links` / `capabilities` / `deny_commands` / `deny_events` / `freeze_prototype` 等 | [安全模型與權限 ACL](/zh-tw/guide/security-acl) |
| `isolation` | Isolation Pattern（`{ .key_hex = "<64 hex>" }`） | [安全模型與權限 ACL](/zh-tw/guide/security-acl) |
| `plugins` / `plugin_sandbox` / `plugin_permissions` | 外掛來源清單、沙箱策略（`.auto` / `.strict` / `.off`）、權限策略（`.allow` / `.prompt` / `.deny`） | [外掛體系](/zh-tw/guide/plugins) |
| `update` | `manifest_url` / `public_key_hex` / `current_version` / `exe_name` / `channel` / `github_repo` / `auto_restart` / `check_interval_min` | [打包、簽章與自動更新](/zh-tw/guide/packaging-updates) |
| `store_encrypted` | 加密 `store`（Windows DPAPI；Linux 明文落盤的邊界見資料指南） | [資料儲存、檔案與網路](/zh-tw/guide/data-storage-network) |

> Flavor 覆寫：`zilt.dev.json` / `zilt.beta.json` / `zilt.prod.json` 與 `zilt.config.json` 的 `flavors` 可在建置期覆寫 `app_name` / `app_id` / `update_channel` / `window` / `security`，透過 `zig build -Dflavor=prod` 或 `zilt build --flavor prod` 選擇（見 [快速開始](/zh-tw/guide/getting-started)）。

## 3. CLI 子命令速查（1.0 凍結 14 項）

| 子命令 | 一行說明 |
|---|---|
| `version` | 列印版本 |
| `help` | 說明（`-h` / `--help`） |
| `doctor` | 環境自檢；`--json` 機器可讀；`--gtk=gtk3` 檢查 GTK3 legacy |
| `info` | 列印目前專案設定摘要 |
| `new <dir> [-t 範本] [-n 名稱]` | 產生自包含專案；`--list` 列出全部範本（需在框架倉庫根目錄執行） |
| `build [--flavor dev\|beta\|prod] [--config extra.json]` | 等價於 `zig build`，透傳 flavor/設定與建置參數 |
| `upgrade [dir]` | 升級專案內 vendored 框架；`--check` 只報告差異；`--framework-root <路徑>` 指定源 |
| `icon <in.png> [-o out.ico] [--sizes 16,32,48,256]` | PNG 轉多尺寸 `.ico` |
| `shot [app] [-o out.png] [--settle ms] [--timeout ms]` | 啟動應用並截圖（Windows / macOS / Linux 桌面） |
| `mcp [app]` | 以 MCP stdio 啟動應用（`zilt mcp agent` 為 Agent 子模式） |
| `plugin ...` | 外掛腳手架 / 管理（`zilt plugin new ...`、`publish`、`registry ...`） |
| `mobile ...` | 行動端殼工程與建置：`mobile init/doctor/build/run`（`--platform ios\|android`） |
| `npm-pack` | 打包 `@zilt/runtime` npm 套件 |
| `self-update` | CLI 自更新（`--manifest --pubkey [--github] [--channel]`） |

## 4. ACL 與 Scope 速查

### 4.1 `Capability` 欄位（`src/app_config.zig` 的 `security.capabilities`）

| 欄位 | 含義 |
|---|---|
| `name` | capability 名稱（便於排查） |
| `windows` | 作用的視窗 `label` 清單（主視窗預設 `"main"`） |
| `local` | 是否作用於本機應用來源（預設 `true`） |
| `remote_origins` | 額外放行的遠端 origin |
| `commands` | 允許呼叫的命令名；自訂命令寫函式名，內建能力寫底層路由名（`__zilt.store` 等） |
| `events` | 允許前端 `emit` 發出的事件名 |
| `receive_events` | 允許前端 `on` 訂閱接收的事件名 |
| `scopes` | 資源級白名單：`fs:` / `http:` / `shell:` |

### 4.2 Scope 語法

| 類別 | 範例 | 說明 |
|---|---|---|
| 檔案系統 | `fs:appData/**`、`fs:documents/*.md` | 根目錄：`appData` / `appConfig` / `appCache` / `documents` / `downloads` / `desktop` / `pictures` / `videos` / `home` / `temp` / `exe` |
| HTTP | `http:https://api.example.com/*` | 按 URL 前綴萬用字元 |
| 子行程 | `shell:git` | 按可執行程式名/模式 |

只要任一 capability 宣告了非空 `scopes`，或存在執行時授權，`fs` / `http` / `shell` 存取就進入 scope 強制模式；編譯期 `scopes` 與執行時 `acl.grant` 取聯集；`deny_commands` / `deny_events` 優先級高於一切授權。

## 5. WML 宣告式屬性（6 項，`docs/WML.md`）

| 屬性 | 作用 |
|---|---|
| `data-zilt-wml` | 在 `<html>` 上啟用 WML（等價 `window.zilt.wml.enable()`） |
| `data-zilt-event="myEvent"` | 點擊時 `emit('myEvent', { id, value, checked })` |
| `data-zilt-window="close"` | 視窗動作：`close / minimize / maximize / restore / center / hide / show / focus / unmaximize / toggleMaximize / fullscreen / unfullscreen` |
| `data-zilt-target-window="2"` | 指定 `data-zilt-window` 的目標視窗數字 id |
| `data-zilt-openurl="https://..."` | 呼叫 `shell.openUrl`（受 `external_links` 策略約束） |
| `data-zilt-confirm="確定執行嗎？"` | 先彈原生確認框，取消則整組動作不執行 |

執行順序固定：**confirm → event → openurl → window**；事件委派分發，動態插入的 DOM 自動生效。

## 6. 常用事件清單

訂閱方式：`window.zilt.on(name, cb)`（回傳取消函式）；接收需在 capability 的 `receive_events` 白名單放行。

| 分類 | 事件名（payload 見對應指南） |
|---|---|
| 選單 / 托盤 / 熱鍵 / 深連結 | `menu`、`trayClick`、`trayHover`、`trayMenu`、`hotkey`、`deepLink` |
| 視窗 | `windowCloseRequested`、`windowFocus`、`windowBlur`、`windowMoved`、`windowResized`、`windowDestroyed`、`windowThemeChanged`、`windowScaleFactorChanged`、`windowKeyBinding` |
| 資料 / 網路 | `fsEvent`、`fsChunk`、`httpChunk`、`httpUploadProgress`、`wsEvent`、`processEvent`、`dropFiles`、`clipboardChanged` |
| 更新 | `updateInfo`、`updateStaged`、`updaterFailed` |
| WebView | `webview.new_window`、`webviewEval`、`webviewCdp`、`webviewsCdp`、`webviewPdf` |
| 行動端 | `pushNotification`、`mobileDialog`、`mobilePick`、`mobileBarcode`、`mobileNfc`、`mobileLocation`、`mobileBiometric`、`nativePluginResult` |

> 後端發送用 `ctx.emit(name, payload)` / `ctx.emitNull(name)` / `ctx.emitTo(window_id, name, payload)` / `ctx.emitJsonTo(window_id, name, json)`；完整方法見 [命令與前後端 IPC](/zh-tw/guide/commands-ipc)。

## 7. 「我想做 X」→ 看哪裡

| 我想做…… | 直接用 | 詳解 |
|---|---|---|
| 保存使用者設定 / 小資料 | `window.zilt.store` | [資料儲存、檔案與網路](/zh-tw/guide/data-storage-network) |
| 讀寫檔案 / 選檔案對話框 | `window.zilt.fs` + `dialog.openFile` / `pickFiles` / `saveFile` | [資料儲存、檔案與網路](/zh-tw/guide/data-storage-network) |
| 本機資料庫 / 交易遷移 | `window.zilt.sql` | [資料儲存、檔案與網路](/zh-tw/guide/data-storage-network) |
| 呼叫第三方 API / 下載上傳 | `window.zilt.http`（原生堆疊，不受 CORS 限制） | [資料儲存、檔案與網路](/zh-tw/guide/data-storage-network) |
| 即時通訊 | `window.zilt.ws` | [資料儲存、檔案與網路](/zh-tw/guide/data-storage-network) |
| 無邊框標題列 / 多視窗 / 內嵌網頁面板 | `window.create` / `webviews.create` / `data-zilt-drag-region` | [多視窗與子 WebView](/zh-tw/guide/windows-webviews) |
| 托盤圖示 / 選單 / 全域熱鍵 / 深連結 | `Config.tray` / `Config.menu` / `Config.hotkeys` / `Config.deep_link` | [托盤、選單、快捷鍵與深連結](/zh-tw/guide/menus-tray-hotkeys) |
| 系統通知 / 工作列進度 / 開機自啟 | `window.zilt.notification` / `taskbar` / `autostart` | [資料儲存、檔案與網路](/zh-tw/guide/data-storage-network) |
| 權限彈窗 / 執行時授權 | `window.zilt.acl` + `security.capabilities` | [安全模型與權限 ACL](/zh-tw/guide/security-acl) |
| 讓 AI Agent 呼叫應用能力 | 在 `src/commands.zig` 寫 `pub fn` → `zilt mcp` | [行動端、MCP 與偵錯](/zh-tw/guide/mobile-mcp-agent) |
| 呼叫第三方外掛 | `window.zilt.invoke('<外掛名>.<命令名>', args)` | [外掛體系](/zh-tw/guide/plugins) |
| 自動更新 / 差分補丁 / 回滾 | `Config.update` + 三個更新事件 + `zilt-keygen` / `zilt-sign` / `zilt-diff` | [打包、簽章與自動更新](/zh-tw/guide/packaging-updates) |
| 打安裝程式 | `zig build bundle`（Win）/ `zig build pack`（Linux） | [打包、簽章與自動更新](/zh-tw/guide/packaging-updates) |
