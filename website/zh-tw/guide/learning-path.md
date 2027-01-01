# 學習路徑與核心概念

第一次接觸 Zilt，不知道該從哪篇讀起？這一頁先用幾分鐘幫你建立整體心智模型（專案裡有什麼、一次建置發生了什麼、哪些概念必須知道），再給出一條從「跑通範本」到「發佈自己的應用」的最短學習路線。之後按需跳到各篇實戰指南即可。

## 1. Zilt 是什麼（一分鐘版）

Zilt 把「前端跑在系統 WebView 裡、後端用 Zig 寫」做成開箱即用的一整套：

- **前端**：HTML / CSS / JS，或任意前端框架（Vue / React / Svelte / Solid / Preact / Angular / Vanilla / HTMX 均有範本）。
- **後端**：Zig 編譯成單一二進位，無 GC、不內嵌瀏覽器引擎、**不啟動本機 HTTP 伺服器**。
- **通訊**：全部走系統 WebView 原生訊息通道（Windows WebView2 `postMessage`、macOS/iOS `WKScriptMessageHandler`、Linux WebKitGTK script message、Android `WebMessageListener`），頁面資產經自訂 scheme（如 `https://zilt.app`、`zilt://app`）或 `WebViewAssetLoader` 從二進位內嵌資源直接供應。
- **能力**：視窗與多視窗、IPC/事件/流、capability ACL、受限檔案存取、SQLite / HTTP / WebSocket、托盤 / 選單 / 全域快捷鍵 / 通知 / 深連結、外掛宿主、差分更新與回滾、NSIS / MSI / MSIX / deb / rpm / AppImage / DMG / APK / AAB 打包、iOS / Android 殼工程、MCP 與 AI Agent 驅動。

執行時模型（簡化）：

```text
┌────────────────────── 系統 WebView（頁面 + 注入的 window.zilt 執行時）──────────────────────┐
│   前端：invoke / emit / on / channel / store / fs / sql / http / window / tray / …          │
└───────────────────────────────────▲───────────────────────────┬─────────────────────────────┘
                        上行（JSON / 二進位）             下行（事件 / 回傳值）
┌───────────────────────────────────┴───────────────────────────▼─────────────────────────────┐
│ Zig dispatch：內建能力（__zilt.*） → 自訂命令（src/commands.zig） → 外掛命令（<plugin>.<cmd>）│
│   ├─ security.allowed：來源信任 → deny 名單 → capability ACL → 資源 scope                    │
│   └─ 各平台原生後端：視窗 / fs / sql / http / 托盤 / 通知 / 更新器 / …                        │
└─────────────────────────────────────────────────────────────────────────────────────────────┘
```

五個平台共用**同一份前端執行時**與**同一套授權語義**，各端只替換傳輸層與原生能力實作。逐項支援情況與已知邊界見 [平臺能力矩陣](/zh-tw/guide/platform-matrix)。

## 2. 一個 Zilt 專案裡有什麼

用 `zilt new` 產生的專案是 **vendored（自包含）模式**：框架原始碼直接複製進專案，不依賴 Zig 套件 hash 拉取，離線也能建置。

```text
my-app/
├─ src/
│  ├─ main.zig          應用進入點：Config（標題/尺寸/托盤/選單/快捷鍵/更新…）+ zilt.run
│  ├─ commands.zig      JS → Zig 命令（每個 pub fn 自動暴露給前端）
│  ├─ events.zig        JS → Zig 事件處理器
│  ├─ app_config.zig    組裝 commands / events / assets + security（ACL 白名單位於此處）
│  ├─ project.zig       應用身份與前端設定：app_name / app_id / version / icon / frontend…
│  ├─ app_meta.zig      建置期寫入的中繼資料（名稱 / id / 版本 / flavor 等）
│  ├─ zilt/             vendored 框架原始碼（含五端平台後端）
│  ├─ tools/            建置輔助、綁定產生、打包工具原始碼
│  └─ mobile_*.zig      行動端函式庫進入點
├─ frontend/            前端工程（範本；bindings/ 為 zig build gen 產生的 TS 綁定）
├─ packages/            6 個獨立 Zig 套件（http / ws / sqlite / mysql / postgres / plugin-kit）
├─ build.zig            建置步驟：frontend / run / dev / gen / test / bundle / pack …
├─ zilt.config.json     flavor（dev / beta / prod）繼承定義
├─ zilt.dev.json / zilt.beta.json / zilt.prod.json   各環境覆寫檔案
└─ build.zig.zon        Zig 依賴與 minimum_zig_version（要求 0.17.1）
```

一次 `zig build run` 背後發生了什麼：

1. `build.zig` 讀取 `src/project.zig` 與 flavor JSON，解析出應用身份（名稱 / app_id / 版本 / 圖示）與前端設定；
2. 掃描 `frontend.dist` 目錄，產生內容定址的內嵌資產表（`zilt_assets`）——資產最終編譯進二進位；
3. 編譯 Zig 後端並連結框架，產物輸出到 `zig-out/bin/`；
4. 執行時注入 `window.zilt` 執行時 JS，頁面用 `window.zilt.invoke(...)` 呼叫後端命令，後端用 `ctx.emit(...)` 向前端推送事件。

## 3. 六條必須先記住的概念

| 概念 | 一句話理解 | 深入閱讀 |
|---|---|---|
| Command / Event / Channel | 前端要結果用 `invoke`（Command）；通知或推送用 `emit` / `on`（Event）；大流量、二進位串流用 `channel` | [命令與前後端 IPC](/zh-tw/guide/commands-ipc) |
| 內建能力 `window.zilt.*` | 不用寫 Zig，前端直接呼叫 `store` / `fs` / `sql` / `http` / `ws` / `dialog` / `window` / `tray` / `menu` / `hotkey` / `notification` 等 | [資料儲存、檔案與網路](/zh-tw/guide/data-storage-network)、[托盤、選單、快捷鍵與深連結](/zh-tw/guide/menus-tray-hotkeys) |
| Capability ACL 與 Scope | 預設 fail-closed：命令、事件收發、`fs` / `http` / `shell` 資源都按視窗與來源白名單授權 | [安全模型與權限 ACL](/zh-tw/guide/security-acl) |
| Flavor（dev / beta / prod） | 同一份程式碼按環境覆寫應用名、App ID（隔離資料目錄）、更新頻道、視窗與安全設定 | [快速開始與專案設定](/zh-tw/guide/getting-started) |
| 打包與更新 | Windows / Linux / macOS / 行動端打包鏈；更新走 ed25519 驗簽 + 差分補丁 + 健康檢查失敗自動回滾 | [打包、簽章與自動更新](/zh-tw/guide/packaging-updates) |
| 外掛（行程外） | 獨立子行程 + manifest + 權限矩陣 + 反向 RPC；前端呼叫名為 `<外掛名>.<命令名>` | [外掛體系](/zh-tw/guide/plugins) |

還有兩條新手最常踩的命名約定，先記下來能少走很多彎路：

1. **自訂命令的參數鍵名不做 camelCase → snake_case 自動轉換**：Zig 結構體寫 `file_path`，JS 就傳 `{ file_path: '...' }`。統一用 `snake_case` 最穩。
2. **不是所有回傳值都能隨便回傳暫存記憶體**：動態字串用 `ctx.allocator` 配置（如 `std.fmt.allocPrint`），不要回傳堆疊上的暫存緩衝。

## 4. 推薦學習路線

### 4.1 七步主線（每步都有可驗證的產出）

| 階段 | 目標 | 讀這篇 | 動手驗證 |
|---|---|---|---|
| 1. 準備 | 裝好 Zig 0.17.1 與平台依賴，自檢全綠 | [快速開始](/zh-tw/guide/getting-started) §1 | `zig build doctor` |
| 2. 跑起來 | 用範本產生專案並彈出第一個視窗 | [快速開始](/zh-tw/guide/getting-started) §2 | `zilt new ...` → `zig build run` |
| 3. 寫後端 | 寫命令、回傳資料、拋錯、事件與串流通道 | [命令與前後端 IPC](/zh-tw/guide/commands-ipc) | 前端 `invoke('greet', { name: 'Zilt' })` |
| 4. 做介面 | 前端頁面、內嵌資產、TS 綁定、dev 模式 | **[實戰教學：第一個完整應用](/zh-tw/guide/first-app)** | `zig build gen` 產生綁定 |
| 5. 用資料與系統能力 | 設定儲存、讀寫檔案、SQLite、HTTP/WS、對話框、子行程、托盤、快捷鍵、通知 | [資料儲存、檔案與網路](/zh-tw/guide/data-storage-network)、[托盤、選單、快捷鍵與深連結](/zh-tw/guide/menus-tray-hotkeys) | 各章可複製的程式碼片段 |
| 6. 收緊安全 | 用顯式 capability 取代 `"*"`，配 scope、CSP、Isolation | [安全模型與權限 ACL](/zh-tw/guide/security-acl) | 權限收窄後應用仍可用 |
| 7. 發佈與進階 | 圖示、打包、自動更新；多視窗 / 外掛 / 行動端 / MCP | [打包、簽章與自動更新](/zh-tw/guide/packaging-updates)、[多視窗與子 WebView](/zh-tw/guide/windows-webviews)、[外掛體系](/zh-tw/guide/plugins)、[行動端、MCP 與偵錯](/zh-tw/guide/mobile-mcp-agent) | `zig build bundle`（Windows）/ `zig build pack`（Linux） |

::: tip 最快上手方式
完全沒有思路時，直接跟著 **[實戰教學：第一個完整應用](/zh-tw/guide/first-app)** 從零做一個待辦清單應用：建立工程 → 寫 Zig 命令 → 寫前端 → 接托盤和快捷鍵 → 收緊 ACL → 改圖示版本 → 打包。全程都是可複製執行的完整程式碼。
:::

### 4.2 按你的背景選讀

- **前端開發者**：快速開始 → 實戰教學 → 資料儲存、檔案與網路 → 安全模型與權限 ACL；前端框架範本（Vue / React / Svelte…）在快速開始 §2 選。
- **Zig / 後端開發者**：學習路徑（本頁）→ 命令與前後端 IPC → 外掛體系 → 打包、簽章與自動更新。
- **從 Tauri 2 / Wails 3 遷移**：平臺能力矩陣（含逐項對比與已知邊界）→ 命令與前後端 IPC → 安全模型與權限 ACL → 托盤、選單、快捷鍵與深連結。
- **為 AI Agent 準備工具面**：行動端、MCP 與偵錯 §2（每個 `commands.zig` 裡的函式自動成為 MCP 工具）。

## 5. 去哪裡讀真實程式碼

- **應用範本**：倉庫 `templates/` 下的 12 套前端範本（`zilt new --list` 可列出：vanilla / htmx / vue / react / svelte / solid / preact / angular 及 TS 變體）與 `templates/mobile/` 行動殼工程。
- **外掛範例**：`plugins/demo`（Zig，覆蓋 echo / fail / emit / 宿主 fs / 宿主 http / 選單 / 設定）與 `plugins/pilot-store`（Node，自持狀態）。
- **官方外掛**：`plugins/official/` 下 30 個官方外掛——10 個無外部依賴的 Node MCP 外掛（github / llm / rss / backup / markdown / crypto / cron / archive / diff / upload）與 20 個純 Zig 原生二進位外掛（vault / s3 / webhook / compress / excel / notes / image-info / data-convert / json-schema / template / mime / datetime / semver / dotenv / text-utils / path-tools / calculator / color / uuid / validate）；完整清單見 [官方外掛目錄](/zh-tw/guide/official-plugins)。
- **獨立套件消費範例**：`examples/standalone-packages/`（不依賴桌面殼，單獨使用 6 個獨立 Zig 套件）。
- **完整手冊**：[docs/ZILT.md](https://github.com/WindChenhy/zilt/blob/main/docs/ZILT.md)（架構、77 項能力矩陣、設定、決策記錄、已知邊界）、[docs/PLUGIN_API.md](https://github.com/WindChenhy/zilt/blob/main/docs/PLUGIN_API.md)（原始碼產生的外掛 API 參考）、[docs/WML.md](https://github.com/WindChenhy/zilt/blob/main/docs/WML.md)（`data-zilt-*` 宣告式綁定規格）。

## 6. 遇到問題時

1. 先查 **[常見問題與疑難排解](/zh-tw/guide/faq)**，覆蓋環境、建置、IPC/權限、打包更新、行動端的高頻問題；
2. 查 API 名稱、設定欄位、事件清單：**[API 速查與設定手冊](/zh-tw/guide/api-cheatsheet)**；
3. 仍未解決：帶上 `zilt doctor` 輸出、版本資訊與最小重現，到 [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) 提問（發帖範本見 [社群門戶](/zh-tw/community/)）。
