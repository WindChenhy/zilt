# 快速開始與專案配置

本指南講清楚三件事：**怎麼拿到可編譯的專案骨架、專案的配置都放在哪、日常開發與升級工作流怎麼跑**。所有命令均對照 Zilt 1.0.1 的源碼與腳手架實現。

::: tip 第一次接觸 Zilt？
建議先讀 [學習路徑與核心概念](/zh-tw/guide/learning-path) 建立整體心智模型；想直接動手，跟著 [實戰教學：第一個完整應用](/zh-tw/guide/first-app) 從零做一個帶托盤、快捷鍵、權限控制和打包的待辦應用。遇到報錯查 [常見問題與疑難排解](/zh-tw/guide/faq)。
:::

## 1. 環境準備與自檢

| 依賴 | 要求 | 說明 |
|---|---|---|
| Zig | **0.17.1** | 必須與 `build.zig.zon` 的 `minimum_zig_version` 一致；Zig 0.x 跨 minor 語法不兼容 |
| Windows | Win10/11 + WebView2 Runtime | 打 NSIS 包需要 `makensis` |
| macOS | Xcode Command Line Tools | 提供 SDK 與 `codesign`；開發期 ad-hoc 簽名免費可用 |
| Linux | GTK4 + WebKitGTK 6.0 開發包（預設） | Debian/Ubuntu 安裝 `libgtk-4-dev libwebkitgtk-6.0-dev pkg-config`；GTK3 legacy 需另行準備對應 dev 包 |

clone 框架後先跑自檢，把 Zig、WebView、GTK、打包工具鏈一次性查清楚：

```sh
git clone https://github.com/WindChenhy/zilt.git
cd zilt
zig build
zig build doctor                  # 或直接执行 ./zig-out/bin/zilt doctor
./zig-out/bin/zilt doctor --json  # JSON 输出，适合脚本或 CI 解析
./zig-out/bin/zilt info           # 打印当前项目配置摘要
```

## 2. 創建專案與選擇模板

::: warning `npm create zilt-app` 當前尚不可用
對應的 `create-zilt-app` npm 包**還沒發佈到 npm registry**。在補齊獨立 CLI 預編譯包與 npm 發佈前，請統一用下面的源碼腳手架。
:::

腳手架從 **`zilt` 倉庫根目錄**讀取 `src/`（`src/zilt` + `src/tools`）和 `templates/`，因此請**在 clone 下來的 `zilt` 目錄裡執行**：

### 方式 A：`zilt new`（推薦，macOS 也必須用這個）

macOS 宿主沒有註冊 `zig build init`（`build.zig` 裡是佔位步驟），而 `zilt` CLI 全平臺都有 `new` 子命令：

```sh
# macOS / Linux
./zig-out/bin/zilt new ../my-app -t react-ts -n my-app

# Windows（PowerShell / CMD）
.\zig-out\bin\zilt.exe new ..\my-app -t react-ts -n my-app
```

### 方式 B：`zig build init`（Windows / Linux 宿主）

通過環境變量傳參（Zig 0.17 的 `build` 步驟不能用 `b.args` 透傳位置參數）：

```sh
ZILT_INIT_TEMPLATE=vue-ts ZILT_INIT_NAME=my-app ZILT_INIT_DEST=../my-app zig build init
```

```powershell
# Windows PowerShell
$env:ZILT_INIT_TEMPLATE="vue-ts"; $env:ZILT_INIT_NAME="my-app"; zig build init
```

### 模板怎麼選

| 類型 | 模板名 | 適用場景 |
|---|---|---|
| 零建置 / 極簡 | `vanilla`、`htmx` | 不想配 Vite、頁面由 HTML/輕量 JS 構成，編譯最快 |
| 主流前端框架（JS） | `vue`、`react`、`svelte`、`solid`、`preact`、`angular` | 熟悉的前端棧直接用 |
| TypeScript 變體 | `vue-ts`、`react-ts`、`svelte-ts`、`preact-ts` | 在對應基礎模板上疊加 `.ts` 源碼與 `typecheck`，配合 `zig build gen` 獲得類型安全 |

生成的專案是 **vendored（自包含）模式**：框架執行時（`src/zilt`、`src/tools`）已經拷進你的專案裡，不依賴 Zig 包 hash 拉取。

生成後的首次運行：

```sh
cd ../my-app

# Vite 系模板（vue / react / svelte / solid / preact / angular 及 TS 變體）：
# 先安裝前端依賴並構建前端到 frontend/dist
cd frontend && npm install && cd ..
zig build frontend

# vanilla / htmx 模板沒有 npm 依賴與構建步驟，直接：
zig build run
```

生成的工程結構、每個文件負責什麼，見 [學習路徑與核心概念](/zh-tw/guide/learning-path)。

## 3. 配置文件都在哪：`src/project.zig` 與 `zilt.config.json`

新手最容易迷糊的是「包名、版本、圖標、前端目錄在哪裡改」。它們分兩層：

### 3.1 `src/project.zig`：純 Zig 元數據（build 腳本與代碼共用）

建置腳本直接 `@import` 它，不需要解析 JSON：

```zig
pub const app_name = "My App";
pub const publisher = "MyOrg";
pub const version = "0.1.0";
pub const app_id = "com.myorg.myapp";        // 影响数据目录路径与单实例标识
pub const exe_name = "my-app.exe";           // Windows 可执行文件名

// 自定义图标（相对项目根）；null = 内置图标。先用 CLI 生成多尺寸 .ico：
// zilt icon assets/logo.png -o frontend/app.ico --sizes 16,32,48,256
pub const icon: ?[]const u8 = "frontend/app.ico";

// 随安装包分发的资源：目录整树复制，单文件原样复制（落到 <安装目录>/resources/...）
pub const resources = [_][]const u8{ "resources" };

// external_bin sidecar：放 <项目根>/bin/<name>-<triple>[.exe]（如 bin/ffmpeg-x86_64-windows-gnu.exe）
// 打包时落到主程序 exe 旁边；运行时配合 window.zilt.process.spawn 调用（argv[0] 传绝对路径）
pub const external_bin = [_][]const u8{};

// 前端构建四件套 + dev 代理设置
pub const frontend = .{
    .dir = "frontend",              // package.json 所在目录
    .dist = "frontend/dist",        // 构建产物目录（嵌入来源；vanilla 模板可等于 dir）
    .dev_command = @as(?[]const u8, "npm run dev"), // dev 时自动启动的前端命令
    .dev_url = @as(?[]const u8, "http://localhost:5173"), // 直连此 dev server（HMR 由它负责）
    .build_command = @as(?[]const u8, "npm run build"),
    // true = 反代模式：保持应用自身 custom scheme origin，把请求转发给 dev_url
    // 适合依赖同源 Cookie / fetch / Service Worker 的前端项目
    .dev_proxy = false,
    .wait_timeout_secs = 90,        // 等待 dev server 就绪的超时秒数
};
```

`frontend.dist` 會被 `build.zig` 的代碼生成轉成內嵌資產表（`zilt_assets`），供 `zig build run`（內嵌模式）與打包發佈使用；`zig build frontend` 步驟專門負責建置前端並嵌入。

### 3.2 `zilt.config.json` 與 flavor（dev / beta / prod 環境隔離）

腳手架同時生成了 `zilt.dev.json`、`zilt.beta.json`、`zilt.prod.json`（flavor 文件）和 `zilt.config.json`（含 `flavors` 繼承定義）。常見用法是用環境名區分**應用名、App ID（隔離 dev 數據目錄）與更新通道**：

```json
{
  "flavors": {
    "dev": { "app_name": "My App Dev", "app_id": "com.myorg.myapp.dev", "update_channel": "dev" },
    "beta": { "extends": "dev", "app_name": "My App Beta", "app_id": "com.myorg.myapp.beta", "update_channel": "beta" },
    "prod": { "extends": "dev", "app_name": "My App", "app_id": "com.myorg.myapp", "update_channel": "stable" }
  }
}
```

編譯時框架還會根據 flavor 生成 `flavor_gen`（提供 `window` 與 `security` 覆蓋補丁），模板 `src/main.zig` 末尾的 `try zilt.run(comptime flavor.window.apply(config));` 會自動應用窗口配置覆蓋。

## 4. 日常開發命令與模式選擇

| 命令 | 作用 | 何時用 |
|---|---|---|
| `zig build dev` | dev 模式執行：啟動 `dev_command` 並等待 `dev_url`，注入 `ZILT_DEV_URL` / `ZILT_DEV_PROXY`（Windows 用內建 `zilt-dev`，Linux / macOS 用專案內 `scripts/dev.sh`） | 日常改前端，要 HMR |
| `zig build run` | 以 embedded 內嵌資產模式執行 | 驗證內嵌資源、自定義 origin 下的行為是否與發佈版一致 |
| `zig build frontend` | 執行前端建置並生成內嵌資產代碼 | 改了前端要重新內嵌時 |
| `zig build test` | 跑專案 Zig 單元測試 | 每次提交前 |
| `zilt build --flavor prod` | 等價於 `zig build -Dflavor=prod`（可加 `--config extra.json` 透傳 `-Dconfig=...`） | 編譯指定環境的版本，讀取 `zilt.<flavor>.json` |
| `zig build bundle` | Windows 打包產出 zip + `setup.exe` | Windows 本地快速打包 |
| `zig build pack` | 多平臺打包編排 | 生成安裝包（詳見 [打包與自動更新](/zh-tw/guide/packaging-updates)） |

前端熱更三選一（按優先級/場景理解）：
1. **`dev_url` 直連**：`Config.dev.url`（或 `frontend.dev_url`）指向 Vite dev server（如 `http://localhost:5173`），HMR 完全交給前端工具鏈。
2. **反代模式**：`frontend.dev_proxy = true` 時注入 `ZILT_DEV_PROXY`，頁面 origin 保持 `https://zilt.app` 這類自定義協議，請求代理到 Vite——解決跨域 Cookie 與 Service Worker 問題。
3. **`dev.dir` 磁盤輪詢**：不配 dev server 時直接讀磁盤目錄，改動後觸發重載（適合 `vanilla`/`htmx` 無建置模板）。

## 5. `zilt` CLI 完整速查

框架根目錄跑完 `zig build` 後，可執行文件在 `zig-out/bin/zilt`（Windows 為 `zilt.exe`），也可加入 `PATH`：

| 子命令 | 用法與說明 |
|---|---|
| `doctor` | 檢查建置環境；`--json` 輸出機器可讀結果；`--gtk=gtk3` 檢查 GTK3 legacy 包名 |
| `info` | 打印當前專案配置摘要 |
| `new <dir> [-t 模板] [-n 名称]` | 生成自包含專案；`--list` 列出全部 12 個模板 |
| `build` | `zilt build [--flavor dev\|beta\|prod] [--config extra.json] [zig build 参数...]` |
| `upgrade [dir]` | 升級專案內 vendored 框架源碼；`--check` 只報告差異不改文件；`--framework-root <路径>` 指定框架源 |
| `icon <in.png>` | PNG 轉多尺寸 `.ico`：`-o out.ico --sizes 16,32,48,256` |
| `mcp [app]` | 以 MCP stdio 啟動應用（支援 `zilt mcp agent` 子模式），詳見 [移動端、MCP 與偵錯](/zh-tw/guide/mobile-mcp-agent) |
| `shot [app]` | 啟動應用並截圖保存 PNG：`-o out.png --settle 500 --timeout 10000` |
| `npm-pack` | 打包 `@zilt/runtime` npm 包（`-o 目录 --name 包名 --version 版本`） |
| `self-update` | CLI 自更新（`--manifest <url> --pubkey <64hex> [--github owner/repo] [--channel stable\|beta]`） |
| `version` | 打印版本 |

## 6. 如何升級專案裡的 vendored 框架

Zilt 專案自帶框架源碼，所以框架發新版（比如 1.0.1 → 1.0.2）時**不會**因為改了遠端依賴就自動變，而是需要你顯式升級：

```sh
# 在框架仓库构建新版 CLI（或准备新版本框架源码目录），先 dry-run 对比
zilt upgrade . --check --framework-root /path/to/new-zilt

# 确认差异后正式同步 src/zilt 与 src/tools 到你的项目
zilt upgrade . --framework-root /path/to/new-zilt

# 升级后必跑
zig build test
zig build check-docs      # 若项目内保留了该门禁
```

## 7. 下一步

- 還沒建立整體概念 / 想系統學習：[學習路徑與核心概念](/zh-tw/guide/learning-path)
- 想跟著完整教學做一個應用：[實戰教學：第一個完整應用](/zh-tw/guide/first-app)
- 寫後端接口給前端調用：[命令與前後端 IPC](/zh-tw/guide/commands-ipc)
- 做無邊框窗口、多窗口、嵌入子 WebView：[多窗口與子 WebView](/zh-tw/guide/windows-webviews)
- 讀寫文件、用 SQLite、發 HTTP 請求：[數據存儲、文件與網路](/zh-tw/guide/data-storage-network)
- 配托盤彈窗、菜單、全局快捷鍵：[托盤、菜單、快捷鍵與深鏈接](/zh-tw/guide/menus-tray-hotkeys)
- 查 API / Config 字段 / 事件清單：[API 速查與設定手冊](/zh-tw/guide/api-cheatsheet)
- 遇到報錯：[常見問題與疑難排解](/zh-tw/guide/faq)
