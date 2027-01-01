# Zilt 社區門戶

Zilt 的社區完全建立在 **GitHub** 上：不需要註冊額外賬號，不需要翻牆進封閉群，所有有價值的問答都會公開沉澱、可被搜索引擎找到。

👉 **直達社區廣場**：[github.com/WindChenhy/zilt/discussions](https://github.com/WindChenhy/zilt/discussions)

## 0. 先學會用：新手學習入口

在提問之前，這幾篇文檔可以幫你更快上手 Zilt：

| 你現在的狀態 | 從這裡開始 |
|---|---|
| 第一次接觸 Zilt，不知道從哪學起 | [學習路徑與核心概念](/zh-tw/guide/learning-path) — 專案結構、核心概念與七步學習路線 |
| 想按範本跟著具體教學做出應用 | [教學總覽](/zh-tw/guide/tutorials) — 筆記應用（Vanilla）、待辦清單（Vanilla）、待辦清單（React + TypeScript） |
| 想查某個 API / 設定欄位 / 事件 | [API 速查與設定手冊](/zh-tw/guide/api-cheatsheet) |
| 報錯、環境問題或平臺能力邊界 | [常見問題與疑難排解](/zh-tw/guide/faq)、[平臺能力矩陣](/zh-tw/guide/platform-matrix) |

## 1. 去哪裡聊什麼事？

| 版塊 | 鏈接 | 適合發佈的內容 |
|---|---|---|
| 📣 Announcements | [版本公告](https://github.com/WindChenhy/zilt/discussions/categories/announcements) | 新版本發佈說明、路線圖變更、社區規則（新人可從 [歡迎帖](https://github.com/WindChenhy/zilt/discussions/1) 開始） |
| 🙋 Q&A | [提問求助](https://github.com/WindChenhy/zilt/discussions/categories/q-a) | 環境搭建失敗、API 不會用、編譯/執行報錯。解決後請點擊 **Mark as answer** 方便後來人 |
| 💡 Ideas | [功能與提案](https://github.com/WindChenhy/zilt/discussions/categories/ideas) | 還沒定型的功能點子、API 設計方案討論、RFC |
| 🎨 Show and tell | [作品展示](https://github.com/WindChenhy/zilt/discussions/categories/show-and-tell) | 曬你用 Zilt 寫的應用！截圖、安裝包、源碼倉庫都歡迎 |
| 🗳️ Polls | [社區投票](https://github.com/WindChenhy/zilt/discussions/categories/polls) | 投票決定下一個切片優先做哪個平臺/插件 |
| 💬 General | [綜合交流](https://github.com/WindChenhy/zilt/discussions/categories/general) | 自我介紹、技術閒聊、不確定發哪個分類的帖子 |

也歡迎直接用**英文**發帖，海外用戶與 Zig 開發者可以直接參與。

## 2. 提問前看一眼：怎樣得到最快解答？

社區目前由作者獨立維護（solo），信息越完整，定位越快。建議在 Q&A 或 Bug Issue 中附上：

1. **Zig 版本**（`zig version`，當前要求 `0.17.1`）與 **Zilt 版本 / commit**。
2. **宿主操作系統**（如 Windows 11 x64、macOS 15 arm64、Ubuntu 24.04）與**目標執行平臺**。
3. **環境自檢輸出**：執行 `zilt doctor`（或框架倉庫內 `zig build doctor`）的完整輸出。
4. **最小復現**：一個最小復現 GitHub 倉庫鏈接（效果最好），或精簡後的命令/配置片段。
5. **期望 vs 實際**：完整報錯文本（不要只截半截），截圖或 `zilt shot` 圖片。

## 3. Issues 與貢獻入口

- **Bug 表單**：[新建 Issue](https://github.com/WindChenhy/zilt/issues/new/choose) → 選擇「Bug 報告」。已確認缺陷請用表單提交，方便打標籤和追蹤進度。
- **功能請求**：邊界明確的需求用「功能請求」表單；模糊想法請先去 Ideas 討論。
- **安全漏洞**：**嚴禁公開提交**，請走 [私有安全公告](https://github.com/WindChenhy/zilt/security/advisories/new)。
- **新手友好的代碼任務**：[good first issue 列表](https://github.com/WindChenhy/zilt/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22)。
- **貢獻指南**：[CONTRIBUTING.md](https://github.com/WindChenhy/zilt/blob/main/CONTRIBUTING.md)（含本地測試門禁、能力清單同步規則與 PR 流程）。

## 4. 公開路線圖與治理文檔

Zilt 的決策、API 凍結承諾與驗收證據全部公開在倉庫 `docs/` 目錄（這些文檔隨 Git 版本演進，保證與代碼一致）：

- 📅 [ROADMAP.md](https://github.com/WindChenhy/zilt/blob/main/docs/ROADMAP.md)：版本切片規劃與當前進度
- 🧊 [API_FREEZE.md](https://github.com/WindChenhy/zilt/blob/main/docs/API_FREEZE.md)：1.0 凍結 API 清單（棄用承諾提前 ≥2 個 minor 版本）
- 🧪 [ACCEPTANCE_v1.0.1.md](https://github.com/WindChenhy/zilt/blob/main/docs/ACCEPTANCE_v1.0.1.md)：當前版本的測試與 CI 驗收記錄
- 📝 [RELEASE_NOTES_1.0.1.md](https://github.com/WindChenhy/zilt/blob/main/docs/RELEASE_NOTES_1.0.1.md)：最新發布說明
- 🔐 [SECURITY.md](https://github.com/WindChenhy/zilt/blob/main/SECURITY.md)：安全策略與披露流程

## 5. 多語言與文檔翻譯

本網站支援 **11 種語言**（右上角語言切換器可直接切換）：簡體中文（根路徑）、English（`/en/`）、繁體中文（`/zh-tw/`）、日本語（`/ja/`）、한국어（`/ko/`）、Español（`/es/`）、Français（`/fr/`）、Deutsch（`/de/`）、Português BR（`/pt/`）、Русский（`/ru/`）、Bahasa Indonesia（`/id/`）。

- **全站 24 頁（22 篇指南 + 首頁 + 社區）**：簡體中文、English、繁體中文為完整正文；日本語 16 頁完整翻譯，8 篇較新頁面（3 篇教學：教學總覽 / 筆記應用 / React 待辦；3 篇操作指南：測試、日誌與除錯 / 效能最佳化 / 整合模式；2 篇外掛文件：製作與匯入外掛 / 官方外掛目錄）以「英文原文 + 日文橫幅」呈現。
- **核心 4 頁已完整翻譯**（首頁、快速開始、平臺能力矩陣、社區指南）：韓、西、法、德、巴葡、俄、印尼。這 7 種語言的側邊欄中帶有 `(English)` 後綴的條目會明確跳轉到英文原文，不偽造翻譯內容（其餘進階與新增頁共 20 篇以英文原文 + 橫幅呈現）。
- 歡迎幫助補全翻譯（無需改配置文件）：這 7 種語言的進階頁目前是「英文原文 + 頂部本地語言提示橫幅」，frontmatter 帶 `i18nFallback: true`。直接打開 `website/<locale>/guide/<slug>.md` 翻譯正文（代碼塊保持原樣），刪掉提示橫幅和 `i18nFallback: true` 標記，重新建置後側欄會自動去掉 `(English)` 標記並換成該語言標題。

## 6. 改善文檔就是最簡單的第一次貢獻

本網站託管於 GitHub Pages，所有頁面源碼都在倉庫 `website/` 目錄下：

- 點擊任意文檔頁右下角的 **「在 GitHub 上編輯此頁」** 鏈接可直接發起修改。
- 改完後 GitHub Actions 會自動建置併發布到 `https://windchenhy.github.io/zilt/`，無需手動部署。
