# 常見問題與疑難排解（FAQ）

遇到報錯先做兩件事：**執行 `zilt doctor`（框架倉庫內 `zig build doctor`）看環境自檢結果**，再對照本頁按階段排查。如果本頁沒有覆蓋，按最後一節的範本到 [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) 提問。

## 1. 環境與安裝

### Q1. `zig build` 報版本不匹配 / 語法錯誤

Zilt 1.0.1 要求 **Zig 0.17.1**（`build.zig.zon` 的 `minimum_zig_version`）。Zig 0.x 跨 minor 語法不相容，請先 `zig version` 核對並切換到 0.17.1。

### Q2. Linux 建置報 `pkg-config` 或找不到 GTK / WebKitGTK

預設後端是 **GTK4 + WebKitGTK 6.0**。Debian / Ubuntu 安裝：

```sh
sudo apt install pkg-config libgtk-4-dev libwebkitgtk-6.0-dev libx11-dev libxext-dev
```

- 使用 **GTK3 legacy** 時加 `-Dgtk=gtk3`，並安裝 `libgtk-3-dev libwebkit2gtk-4.1-dev`；
- 報錯訊息會直接列出目前缺少的套件名（來自 `build.zig` 的 `pkg-config` 探測）；
- Linux 首次建置可能要等 ~1 分鐘（建置期 `translate-c` 翻譯 GTK 標頭檔），之後命中快取，屬正常現象。

### Q3. Windows 執行/打包缺 WebView2 或 `makensis`

- 執行需要系統 **WebView2 Runtime**（Win11 自帶；Win10 可能需安裝）；
- 打 NSIS 安裝器需要 `makensis` 在 `PATH` 中（`zilt doctor` 會檢查）；
- WebView2 供應模式可透過環境變數控制（`ZILT_WEBVIEW2_MODE`：`download / embed / offline / skip`），詳見 [平臺能力矩陣](/zh-tw/guide/platform-matrix)。

### Q4. macOS 報缺 SDK / `codesign`，或 `zig build init` 不可用

先執行 `xcode-select --install` 安裝命令列工具。macOS 宿主上 `zig build init` 是佔位步驟，**請統一用 `zilt new` 建立專案**（見 [快速開始](/zh-tw/guide/getting-started)）。

### Q5. `npm create zilt-app` 回傳 404

`create-zilt-app` 目前**尚未發佈到 npm registry**。請按 [快速開始](/zh-tw/guide/getting-started) 在 clone 的框架倉庫裡建置 CLI 後用 `zilt new` 產生專案（或 Windows / Linux 宿主用 `ZILT_INIT_TEMPLATE=... zig build init`）。

## 2. 建立專案與日常開發

### Q6. `zilt new` 報找不到範本 / `SourceMissing`

`zilt new` 會從**目前工作目錄**讀取 `src/zilt`、`src/tools`、`packages` 與 `templates/`，因此必須在 clone 下來的 **zilt 框架倉庫根目錄**執行（而不是任意目錄）。

### Q7. `zig build run` 開啟空白頁 / 404 / 前端改動沒生效

按順序檢查：

1. **前端產物目錄是否正確**：`frontend.dist`（在 `src/project.zig`）必須指向真實建置產物目錄。Vite 系範本是 `frontend/dist`（先 `cd frontend && npm install && npm run build`，或 `zig build frontend`）；`vanilla` 範本的 `dist` 就是 `frontend/` 本身；
2. **資產是建置期內嵌的**：改了前端檔案後需要重新執行 `zig build run`（或 `zig build frontend` 後再執行）；只重新整理視窗不會更新內嵌資源；
3. 建置日誌若出現 `[zilt] 前端 dist 遍歷失敗：資產表為空——先執行 zig build frontend`，說明 `frontend.dist` 目錄不存在或路徑寫錯；
4. 如果頁面存取了外部 URL 或不在允許清單的來源，檢查 `security.navigation_origins` / `external_links`（預設 `.deny`）。

### Q8. `zig build dev` 報錯，或 dev server 等待逾時

- `zig build dev` 在 Windows / Linux / macOS 三桌面宿主均可用：Windows 由內建 `zilt-dev` 編排，Linux / macOS 由腳手架隨專案拷貝的 `scripts/dev.sh`（POSIX）編排（缺少腳本時重新 `zilt new`，或從框架倉庫複製 `scripts/dev.sh` 到專案 `scripts/`）；框架倉庫自身同樣適用；
- `dev` 會啟動 `frontend.dev_command`（預設 `npm run dev`）並等待 `frontend.dev_url`（預設 `http://localhost:5173`），超過 `wait_timeout_secs`（預設 90 秒）會逾時。連接埠被佔用時改 `dev_url` 或結束佔用連接埠的行程；Linux / macOS 需要 `bash`（macOS 自帶；連接埠探測優先 `/dev/tcp`，不可用時退回 `nc -z`）；
- 前端依賴同源 Cookie / Service Worker 時，設定 `frontend.dev_proxy = true`（反向代理模式保持應用自身 origin，由後端把應用 scheme 請求轉發到 dev server）；
- `vanilla` / `htmx` 範本沒有 dev server（`dev_command` / `dev_url` 為 `null`），`zig build dev` 等同以目前資產直接執行，日常開發用 `zig build run` 即可。

### Q9. 改了 `src/project.zig` 不生效 / 應用名、圖示沒變

檢查是否改在了框架倉庫的 `src/project.zig`（要改的是**產生專案根目錄**下的 `src/project.zig`），以及是否被 flavor 檔案覆寫：`zilt.config.json` 的 `flavors` 與 `zilt.<flavor>.json` 的優先級高於 `project.zig` 基礎值。改完重新 `zig build run` / 重新打包。

### Q10. 首次建置很慢、快取目錄很大

`.zig-cache`、`.zilt-cache-assets`、`.zilt-out` 都是建置快取/產物，可以安全刪除後重建（下次會重新編譯）。第一次 Linux 建置的 `translate-c` 慢是預期行為。

## 3. IPC、事件與權限

### Q11. `invoke` 報參數缺失 / 拿到 `undefined`

自訂命令的參數鍵名**不會**自動做 camelCase → snake_case 轉換：Zig 結構體欄位叫 `file_path`，JS 就必須傳 `{ file_path: '...' }`。統一建議 Zig 參數結構體與前端 JSON 都用 `snake_case`。只有 `window.create` 等少數內建 API 做了顯式映射（完整映射表見 [多視窗與子 WebView](/zh-tw/guide/windows-webviews)）。

### Q12. 命令回傳的字串亂碼或為空

回傳的動態字串/切片必須用 `ctx.allocator` 配置（如 `std.fmt.allocPrint(ctx.allocator, ...)`），不要回傳函式堆疊上的暫存緩衝。另外注意：JSON 結構體欄位名要與前端讀取的鍵一致。

### Q13. 前端呼叫報 `PermissionDenied` / 命令被拒絕

Zilt 預設 **fail-closed**：未顯式授權的命令、事件收發、資源存取都會被拒絕。逐項檢查 `src/app_config.zig` / `src/main.zig` 裡的 `security`：

1. `.commands` 是否包含自訂命令名；前端用到的內建能力底層路由名（`__zilt.store` / `__zilt.fs` / `__zilt.window` / `__zilt.dialog` 等）也佔 `.commands` 名額——不確定時用 `await window.zilt.commands.metadata()` 查；
2. `.receive_events` 是否包含前端 `on` 訂閱的事件（如 `menu`、`hotkey`、`updateInfo`）；
3. 前端 `emit` 給後端的事件是否在 `.events` 白名單且 `events.zig` 有同名 `pub fn`；
4. 檔案 / HTTP / 子行程還需要資源級 `scopes`（`fs:documents/**`、`http:https://api.example.com/*`、`shell:git`），或執行時 `window.zilt.acl.grant(...)` 授權；
5. `deny_commands` / `deny_events` 優先級最高，檢查是否誤配。

### Q14. 事件收不到（`menu` / `hotkey` / `updateInfo` 等）

- 訂閱的事件必須在 `.receive_events` 白名單裡；
- 後端是 `ctx.emit`（廣播）還是 `ctx.emitTo(window_id, ...)`（只發指定視窗）？多視窗時確認目標視窗 `label` / id 是否正確；
- 在頁面初始化階段就註冊 `window.zilt.on(...)`；冷啟動的 `deepLink` 會在頁面導覽完成後派發，不會錯過；
- 在 Zig 裡直接傳結構體給 `ctx.emit` 即可，不需要手動序列化；字串 JSON 用 `ctx.emitJsonTo` 更直白。

### Q15. 頁面裡 `window.zilt` 是 `undefined`

`window.zilt` 由 Zilt 注入的執行時提供，只有**透過 Zilt 應用載入的頁面**（內嵌資產或設定的 `dev_url`）才有。用瀏覽器直接開啟 `frontend/index.html` 或存取其他來源不會注入執行時。開發偵錯請用應用內 `window.zilt.webview.devtools()` 開啟 DevTools。

## 4. 打包、簽章與更新

### Q16. 安裝程式 / 應用被 SmartScreen 或 Gatekeeper 攔截

官方 Release **未配置商業簽章憑證**：Windows `setup.exe` 未簽章；macOS `.app` 是 ad-hoc codesign、未用 Developer ID 簽章也未公證。本機驗證可右鍵「更多資訊 → 仍要執行」/「仍要開啟」；正式分發請配置自己的憑證與公證（見 [打包、簽章與自動更新](/zh-tw/guide/packaging-updates)）。每個 Release 附件附帶 `SHA256SUMS.txt` 與 `release-manifest.json`，可用 `shasum -a 256 -c SHA256SUMS.txt` 校驗。

### Q17. 自動更新檢查/下載失敗，或驗簽不通過

- 清單 `signature` 必須由與 `Config.update.public_key_hex` 配對的 ed25519 私鑰簽章（`zilt-keygen` 產生、`zilt-sign` 簽章），`sha256` 必須與更新包一致；
- GitHub Releases 模式（`github_repo = "owner/repo"`）讀取 Release 附件裡名為 **`zilt-manifest.json`** 的資產作為實際清單；
- 前端監聽 `updateInfo` / `updateStaged` / `updaterFailed`，其中 `updaterFailed.payload.stage` 會標明 `"check"` / `"download"` / `"stage"` 與具體錯誤；
- `channel = "beta"` 同時接受 stable 與 beta 清單；「略過此版本」記錄在 `skipped.json`。

### Q18. 為什麼 macOS 更新包不是差分 / 包體大

macOS 整個 `.app` 束做了簽章，不能局部替換檔案否則破壞簽章，所以整束更新採用**全量 staging**；裸可執行檔仍支援差分。Windows / Linux 支援差分補丁 + 健康檢查失敗自動回滾。

### Q19. 更新後啟動失敗會回滾嗎

會。更新先下載/套用到 staged 暫存區並驗證，健康檢查失敗自動回滾舊版本；`auto_restart` 下 macOS 透過獨立 helper 拉起新二進位，新行程非 0 退出則還原舊版本。

## 5. 平台能力邊界

### Q20. 呼叫 `window.zilt.mobile.*` 回傳 `MobileNotAvailable`

`mobile.*`、`barcode`、`nfc`、`push`、`nativePlugins` 等是行動端專屬能力，桌面端簽署為不可用時會如實報錯，不會偽造成功。完整邊界見 [平臺能力矩陣](/zh-tw/guide/platform-matrix)。

### Q21. CDP / `captureScreenshot` / `printToPdf` 不可用

- `webview.cdp`、`captureScreenshot`、`setExtraHeaders`、`printToPdf` 以及 Agent 虛擬輸入 `input.*` **僅 Windows 實作**；
- 跨平台截圖請用 CLI 的 `zilt shot`（Windows / macOS / Linux 桌面均已實作，v1.0.1-h）；
- macOS 未支援每視窗代理（`per_window_proxy` 登記為 `must_not_have`）；子 WebView 的 CDP 在 macOS / Linux 回傳 `NotSupported`；
- Linux 子 WebView 瀏覽器加速鍵僅記錄；`ws` 四端可用、`http` 五端可用；macOS 無串流 channel（二進位 IPC 為訊框化通道，非零複製）。

### Q22. 行動端掃碼 / NFC / 推送失敗

- `barcode.scan` 無相機或未授權會回傳錯誤；`nfc.read` / `write` 無硬體回傳 `NfcUnavailable`；`push.register` 未配置 APNs / FCM 或模擬器會回傳明確錯誤碼；
- iOS / Android 已有編譯檢查與模擬器/emulator CI，但**真機驗證整體暫緩**，上架前務必在真機自測。

### Q23. 外掛權限被拒 / MCP 回傳 `ToolNotAllowed`

- 外掛 manifest 裡的 `permissions` 只是「申請」：最終受 `Config.plugin_permissions`（`.allow` 預設 / `.prompt` / `.deny`）與使用者執行時授權控制，**deny 優先**。第三方外掛建議設為 `.prompt`；CI / headless 可用環境變數 `ZILT_PLUGIN_PERMISSIONS` 覆寫；
- `plugin_sandbox = .strict` 在平台沙箱能力不足時會**拒絕載入**外掛（`.auto` 為盡力而為）；
- MCP 工具呼叫受 `tools_allowlist` 工具級白名單約束，名單外的工具回傳 `ToolNotAllowed: <名字>`；這屬於設計行為，按 [行動端、MCP 與偵錯](/zh-tw/guide/mobile-mcp-agent) 配置白名單即可。

## 6. 行動端工具鏈

### Q24. Android 建置失敗

需要 **JDK 17 + Android SDK + NDK r27**；先跑 `zilt mobile doctor --platform android` 看缺什麼。注意 `zilt mobile build --platform android --release` 產出的是 **AAB（bundleRelease）** 而不是 APK。

### Q25. iOS 模擬器出現 Keychain 斷言警告

iOS 模擬器的 ad-hoc 簽章無法同時滿足 Keychain entitlement 與 taskgated 校驗，相關斷言已降級為警告而非硬門禁，屬已知限制；真機行為以實際裝置驗證為準。

## 7. 遇到本頁沒覆蓋的問題，怎樣最快得到解答

1. 執行 `zilt doctor` / `zilt doctor --json`（或框架倉庫內 `zig build doctor`），保存完整輸出；
2. 準備：`zig version`、Zilt 版本 / commit、宿主 OS 與目標平台；
3. 給出**最小重現**（最好是一個最小 GitHub 倉庫，或精簡後的命令 / 設定 / 程式碼片段）+ 完整報錯文字 + 預期 vs 實際；
4. 到 [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) 發帖；解決後記得點 **Mark as answer** 方便後來人。已確認的 Bug 請用 [Issue 表單](https://github.com/WindChenhy/zilt/issues/new/choose) 提交；**安全漏洞嚴禁公開**，請走 [私有安全公告](https://github.com/WindChenhy/zilt/security/advisories/new)。

> 常用偵錯手段：`await window.zilt.webview.devtools()` 開啟頁內 DevTools；`zilt shot <exe> -o shot.png` 截圖驗證；`window.zilt.log('info', '...')` 與框架日誌 `zilt.log` 排障；`zilt info` 列印專案設定摘要。
