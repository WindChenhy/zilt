# 平臺能力矩陣與已知邊界

## 0. 我該看哪一頁？（使用手冊速查）

按你想做的事直接跳對應實戰章節，裡面都有可直接抄的代碼示例：

| 你想做什麼 | 去哪看 |
|---|---|
| 第一次接觸 Zilt：建立核心概念 + 知道按什麼順序學 | [學習路徑與核心概念](/zh-tw/guide/learning-path) |
| 跟著完整教學做一個帶托盤、快捷鍵、權限控制和打包的應用 | [實戰教學：第一個完整應用](/zh-tw/guide/first-app) |
| 搭建專案、改包名/圖標/前端目錄、dev 熱更、升級框架版本 | [快速開始與專案配置](/zh-tw/guide/getting-started) |
| 查 `window.zilt` API、`Config` 字段、CLI、ACL scope、WML 屬性、事件清單 | [API 速查與設定手冊](/zh-tw/guide/api-cheatsheet) |
| 遇到報錯（環境/構建/IPC 權限/打包更新/移動端） | [常見問題與疑難排解](/zh-tw/guide/faq) |
| 寫 Zig 命令、前後端互傳數據、流式進度推送、HTML 屬性綁定按鈕 | [命令與前後端 IPC](/zh-tw/guide/commands-ipc) |
| 限制頁面權限、配 CSP、文件/網路白名單、Isolation 隔離、外鏈策略 | [安全模型與 ACL](/zh-tw/guide/security-acl) |
| 無邊框窗口、自定義標題欄、多窗口、內嵌子 WebView 面板 | [多窗口與子 WebView](/zh-tw/guide/windows-webviews) |
| 存設置、讀寫文件、SQLite/MySQL 數據庫、HTTP/WS、選文件彈窗、跑子進程 | [數據存儲、文件與網路](/zh-tw/guide/data-storage-network) |
| 托盤彈窗、菜單欄/右鍵菜單、全局快捷鍵、URL Scheme 深鏈接、單實例 | [托盤、菜單、快捷鍵與深鏈接](/zh-tw/guide/menus-tray-hotkeys) |
| 加載第三方插件、寫插件 manifest、管理插件權限與設置 | [插件體系](/zh-tw/guide/plugins) |
| 打安裝包、配簽名證書、配 GitHub Releases 自動更新與回滾 | [打包、簽名與自動更新](/zh-tw/guide/packaging-updates) |
| 做 iOS/Android 應用、接 AI 助手（MCP）調用應用命令、自動截圖 | [移動端、MCP 與偵錯](/zh-tw/guide/mobile-mcp-agent) |

Zilt 維護一份唯一的機器可讀能力清單（`src/zilt/platform/interface.zig`），並強制執行**防漏登記、防虛報**：已實現的能力必須登記，未實現的能力禁止登記。文檔中的數字由 `zig build check-docs` 強制與源碼保持一致。

當前（v1.0.1）共登記 **77 項獨立能力**，各平臺已實現計數如下：

| 平臺 | 已實現能力數 | 主要技術底座 |
|---|---|---|
| Windows | **63** | WebView2（手寫 COM 綁定）+ Win32 |
| Linux | **55** | GTK4（預設）/ GTK3 legacy + WebKitGTK |
| macOS | **51** | WKWebView + Cocoa / AppKit |
| iOS | **30** | WKWebView + UIKit（含移動端專屬 `data_partition` / `incognito`） |
| Android | **28** | Android WebView + Kotlin/Java 橋接殼 |

> 移動端能力數少於桌面端屬於預期：移動 OS 本身不提供部分桌面窗口概念（如系統托盤、任意窗口拖拽縮放），同時移動端也擁有少量獨佔能力（如 iOS 的按窗口數據分區與無痕模式），因此跨平臺對等集合按 28 項交集計算。完整 77 項逐項支援表見 [ZILT.md §2 平臺能力矩陣](https://github.com/WindChenhy/zilt/blob/main/docs/ZILT.md)。

## 桌面端亮點能力

- **多窗口與窗口管理**：多窗口創建/銷燬、父子窗口、無邊框、置頂、全屏、`window mask`（macOS 用圖層 alpha 裁剪外觀，命中區域仍為矩形）、窗口狀態持久化。
- **子 WebView（`webviews.*`）**：在主窗口內嵌多個獨立 WebView 視圖並控制位置尺寸、導航、用戶代理與 JS 執行。macOS 的 `tray_attach_window` 還能讓菜單欄托盤圖標左鍵直接喚起附著窗口。
- **系統托盤與菜單**：多模式托盤（菜單模式 / attach 附著窗口模式）、動態菜單、托盤圖標與菜單圖標。
- **系統集成交互**：文件/目錄對話框、拖放、剪貼板、全局快捷鍵、開機自啟、系統通知、文件關聯（三桌面端支援）、文件監聽（`fs_watch`）。
- **WebView 隔離與 profile**：Windows WebView2 四種執行時供應模式、按窗口 `partition`（持久化分區）與 `incognito`（無痕）配置。

## 誠實披露的已知邊界（v1.0.1）

以下專案**明確不支援或存在限制**，選型前請務必知悉：

| 專案 | 現狀 |
|---|---|
| macOS 每窗口獨立代理（`per_window_proxy`） | **未支援**。WebKit 的 `WKWebsiteDataStore.proxyConfigurations` 僅通過 Swift overlay API 暴露，沒有可直接調用的 Objective-C 構造類。macOS 能力清單中明確登記為 `must_not_have`。 |
| Android 每窗口存儲隔離 / 無痕 | Android 系統 WebView 無對應 API，不登記該能力。 |
| CDP（Chrome DevTools Protocol）偵錯 | 僅 Windows（WebView2）提供完整 CDP 支援；macOS / Linux 子 webview 的 CDP 調用返回 `NotSupported`。 |
| 虛擬輸入 `input.*` | 僅 Windows 實裝，用於自動化與 Agent 交互測試。 |
| 非零拷貝二進制 IPC | Windows 有原生二進制消息支援；macOS / Linux 的二進制幀投遞基於 base64 文本分幀，非零拷貝。 |
| `.app` 束差分更新 | macOS 整束簽名導致只能全量 staging，不做局部差分；裸二進制差分可用。 |
| 移動端真機驗證 | iOS / Android 已具備編譯檢查與模擬器/emulator CI 驗證，但**真機驗證整體暫緩（當前無真機設備）**，標註未真機驗證的能力請先在目標設備自測。 |
| 安全外審與安裝包簽名 | 獨立第三方安全外審未委託執行；官方 Release 附件未做商業證書籤名/公證（詳見 [打包與簽名](/zh-tw/guide/packaging-updates)）。 |

## 與 Tauri 2 / Wails 3 的詳細對比

想看逐項事實對照（含 Tauri GTK3、Wails v3 版本狀態、包體積、差分更新、多窗口支援等引用來源），閱讀倉庫裡的對比文檔：

👉 [COMPARISON_TAURI2_WAILS3.md](https://github.com/WindChenhy/zilt/blob/main/docs/COMPARISON_TAURI2_WAILS3.md)
