---
layout: home

hero:
  name: Zilt
  text: "Zig + 系統 WebView 跨平臺應用框架"
  tagline: "無 GC 單二進制 · 極小安裝包 · 嚴格權限 ACL · 差分回滾更新 · 桌面與移動五平臺"
  image:
    src: /logo.svg
    alt: "Zilt Logo"
  actions:
    - theme: brand
      text: "快速開始"
      link: /zh-tw/guide/getting-started
    - theme: alt
      text: "瀏覽平臺能力矩陣"
      link: /zh-tw/guide/platform-matrix
    - theme: alt
      text: "加入社區討論"
      link: https://github.com/WindChenhy/zilt/discussions

features:
  - icon: ⚡
    title: "極小產物與原生性能"
    details: "後端使用 Zig 編寫，無執行時 GC 負擔，直接驅動系統 WebView（WebView2 / WKWebView / WebKitGTK）。v1.0.1 Windows NSIS 安裝包約 1.37 MB。"
  - icon: 🔒
    title: "預設嚴格的細粒度 ACL"
    details: "前後端命令、事件訂閱與接收均按 capability 白名單授權；支援 Isolation Pattern 隔離、CSP、插件執行時權限申請與撤銷。"
  - icon: 🔄
    title: "內置差分更新與回滾"
    details: "支援二進制差分補丁（ed25519 驗籤 + SHA256 複核）、健康檢查失敗自動回滾與自動重啟，可直接配合 GitHub Releases 做免費分發。"
  - icon: 🖥️
    title: "五平臺能力矩陣"
    details: "Windows / macOS / Linux（預設 GTK4）桌面三端 + iOS / Android 移動端，共登記 77 項獨立能力，支援多窗口、子 WebView 與窗口 mask。"
  - icon: 🧩
    title: "插件平臺 v2 與開放生態"
    details: "進程外插件監督、權限矩陣、反向 RPC 與 30 個官方插件（10 Node + 20 純 Zig 原生），支援進程內命令與外部插件協同。"
  - icon: 🤖
    title: "為 Agent 時代設計"
    details: "內置 MCP stdio 直連與 Agent 生命週期工具面，配合命令內省與 `zilt shot` 截圖能力，讓 AI 工具也能驅動和偵錯桌面應用。"
---

## 具體教學（按範本選）

| 教學 | 範本 / 框架 | 你會做出什麼 |
|---|---|---|
| [筆記應用](/zh-tw/guide/tutorial-notes) | Vanilla | 雙欄筆記應用：原生檔案對話框匯入匯出 JSON、500ms 防抖自動儲存、字數統計 |
| [待辦清單（Vanilla）](/zh-tw/guide/first-app) | Vanilla | 托盤常駐待辦：命令/事件、托盤選單、全域快捷鍵、ACL、打包 |
| [待辦清單（React + TypeScript）](/zh-tw/guide/tutorial-react-todo) | react-ts | 自動產生 TS 型別綁定、React 整合、`zig build dev` HMR 開發 |
| [教學總覽](/zh-tw/guide/tutorials) | — | 按範本 / 框架 / 應用類型選擇教學 |

## 從哪裡開始學？

| 你的目標 | 推薦入口 |
|---|---|
| 第一次了解 Zilt | [學習路徑與核心概念](/zh-tw/guide/learning-path)：10 分鐘建立專案結構與核心概念，附七步學習路線 |
| 馬上動手做一個應用 | [實戰教學：第一個完整應用](/zh-tw/guide/first-app)：從零做出帶托盤、快捷鍵、ACL 安全收斂和打包的待辦清單應用 |
| 查 API / 設定 / 事件 / WML / ACL | [API 速查與設定手冊](/zh-tw/guide/api-cheatsheet) |
| 遇到報錯或不確定平臺是否支援 | [常見問題與疑難排解](/zh-tw/guide/faq)、[平臺能力矩陣](/zh-tw/guide/platform-matrix) |
| 想參與社區 | [社區門戶](/zh-tw/community/)：提問、提案、展示作品、翻譯與貢獻 |

::: tip 社區與文檔
官方文檔與社區均託管在 GitHub 免費基礎設施上。使用過程中遇到任何問題，歡迎前往 [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) 提問，或到 [社區門戶](/zh-tw/community/) 瞭解如何參與。
:::
