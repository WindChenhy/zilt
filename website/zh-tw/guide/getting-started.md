# 快速開始

本指南帶你從源碼創建並執行第一個 Zilt 應用。Zilt 生成的專案採用 **vendored 自包含模式**：腳手架會把框架執行時源碼（`src/zilt`、`src/tools`）直接複製進新專案，你的專案獨立建置、不依賴 Zig 包管理器下載框架。

## 1. 環境準備

| 依賴 | 版本要求 | 說明 |
|---|---|---|
| Zig | **0.17.1** | 以 `build.zig.zon` 的 `minimum_zig_version` 為準；Zig 0.x 跨 minor 版本語法不兼容 |
| Windows | Windows 10/11 + WebView2 Runtime | 打包 NSIS 需 `makensis` |
| macOS | Xcode Command Line Tools | 需要 macOS SDK 與 codesign（本機 ad-hoc 簽名免費可用） |
| Linux | GTK4 + WebKitGTK 6.0 開發包（預設） | 例如 Ubuntu/Debian 安裝 `libgtk-4-dev`、`libwebkitgtk-6.0-dev`、`pkg-config`；亦支援 GTK3 legacy 模式 |
| 前端（可選） | Node.js 20+ | 純 vanilla 模板不強制要求前端建置；Vue/React 等模板按模板內 `package.json` 安裝 |

## 2. 獲取框架並自檢

::: warning 當前腳手架分發說明（如實告知）
`npm create zilt-app` 對應的 npm 包 **尚未發佈到 npm registry**，暫時不要用它作為入口。請按下面的源碼方式創建專案（後續版本會補齊獨立 CLI 預編譯包與 npm 發佈）。
:::

```sh
git clone https://github.com/WindChenhy/zilt.git
cd zilt
zig build            # 编译框架、工具与 zilt CLI（输出到 zig-out/bin/）
zig build doctor     # 检查 Zig、WebView、GTK 与打包工具链环境
```

## 3. 創建新專案

腳手架預設讀取框架倉庫根目錄下的 `src/` 與 `templates/`，因此**請在 clone 下來的 `zilt` 目錄根部執行**。

### 方式 A：全平臺通用（含 macOS 推薦）

使用剛編譯出的 `zilt` CLI：

```sh
# macOS / Linux
./zig-out/bin/zilt new ../my-app -t vanilla

# Windows（PowerShell 或 CMD）
.\zig-out\bin\zilt.exe new ..\my-app -t vanilla
```

常用參數：

- `-t, --template <名称>`：指定前端模板
- `-n, --name <名称>`：專案名（字母/數字/`-`/`_`，預設 `my-zilt-app`）
- `--list`：列出全部可選模板

### 方式 B：`zig build init`（僅 Windows / Linux 宿主）

```sh
# macOS 宿主未注册 zig build init，请使用上面的方式 A
ZILT_INIT_TEMPLATE=vanilla ZILT_INIT_NAME=my-app zig build init
```

Windows PowerShell 等價寫法：

```powershell
$env:ZILT_INIT_TEMPLATE="vanilla"; $env:ZILT_INIT_NAME="my-app"; zig build init
```

可用模板共 12 套：`vanilla`、`vue`、`react`、`svelte`、`solid`、`preact`、`htmx`、`angular`，以及對應的 TypeScript 變體 `vue-ts`、`react-ts`、`svelte-ts`、`preact-ts`。

## 4. 執行與開發

進入生成的專案目錄：

```sh
cd ../my-app          # 或你指定的目录

zig build dev         # 开发模式（支持 dev 资产配置、前端热更 / HMR / 反代）
zig build run         # 以 embedded 内嵌资产模式直接运行
zig build gen         # 生成前端 TS 类型绑定与能力清单
zig build test        # 运行项目测试
zig build pack        # 打包当前平台发行产物
```

### 生成的專案結構

```text
my-app/
├── build.zig / build.zig.zon   # 构建脚本（已内嵌 vendored 框架源码）
├── src/
│   ├── main.zig                # zilt.Config 与 zilt.run 入口
│   ├── commands.zig            # 暴露给前端的 Zig 命令（自动导出 TS 类型）
│   ├── events.zig              # 事件定义
│   └── app_config.zig          # 安全 ACL、资产与能力配置
├── frontend/                   # Web 前端源码
└── zilt.config.json            # dev / beta / prod flavor 覆盖配置
```

`zilt.config.json` 支援按環境覆蓋應用名、App ID 與更新通道（如 `dev` / `beta` / `prod`），並通過 `extends` 繼承基礎 flavor。

## 5. 下一步

- 學習前後端互調：閱讀 [命令與前後端 IPC](/zh-tw/guide/commands-ipc)
- 收緊應用權限：閱讀 [安全模型與權限 ACL](/zh-tw/guide/security-acl)
- 發佈安裝包與自動更新：閱讀 [打包、簽名與自動更新](/zh-tw/guide/packaging-updates)
- 遇到問題：帶上 `zilt doctor` 輸出到 [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) 提問
