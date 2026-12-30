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
    details: "進程外插件監督、權限矩陣、反向 RPC 與 10 個官方插件，支援進程內命令與外部插件協同。"
  - icon: 🤖
    title: "為 Agent 時代設計"
    details: "內置 MCP stdio 直連與 Agent 生命週期工具面，配合命令內省與 `zilt shot` 截圖能力，讓 AI 工具也能驅動和偵錯桌面應用。"
---

::: tip 社區與文檔
官方文檔與社區均託管在 GitHub 免費基礎設施上。使用過程中遇到任何問題，歡迎前往 [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) 提問，或到 [社區門戶](/zh-tw/community/) 瞭解如何參與。
:::
