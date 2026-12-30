# 打包、簽名與自動更新

Zilt 把打包腳本、安裝包元數據生成與差分更新工具鏈直接做進了建置與 CLI 工具中，不需要額外安裝第三方打包框架。

## 1. 各平臺打包格式

在應用專案根目錄執行 `zig build pack`（或按專案 README 的打包命令）：

| 平臺 | 產出格式 | 說明 |
|---|---|---|
| Windows | NSIS `-setup.exe`、`zip` 便攜包 | 支援自定義圖標、文件關聯與卸載器 |
| macOS | Universal `.app` + `.dmg`（x86_64 + arm64 雙架構）、MAS `.pkg` | `lipo` 合併雙 slice；支援 entitlements 配置與 `notarytool` 公證腳本 |
| Linux | `.deb`、`.rpm`、AppImage / `.squashfs`、Flatpak manifest、AUR `PKGBUILD` | 預設面向 GTK4 / WebKitGTK 6.0 |

## 2. 代碼簽名與公證（如實說明）

### 使用你自己的證書籤名

- **Windows**：通過倉庫發佈流水線的 secrets（或本地簽名參數）配置代碼簽名證書；未配置時產物為未簽名狀態。
- **macOS**：設置 `ZILT_MACOS_CODESIGN_IDENTITY`（Developer ID Application 證書名）後，生成的 `codesign.sh` 會用該身份簽名 `.app`；未配置或環境變量為空字符串時自動回落到 **ad-hoc 簽名（`-`）**。公證通過 `APPLE_ID` 等環境變量驅動 `notarytool` 腳本。
- **MAS pkg**：需要 Apple Distribution / Mac App Distribution 安裝器證書身份，與 Developer ID 分開配置。

### 當前官方 Release v1.0.1 的簽名狀態

Zilt 官方倉庫當前**未配置商業簽名 secrets**，因此官方 Release v1.0.1 的附件狀態為：

- Windows `setup.exe`：未簽名，首次執行可能觸發 SmartScreen 提示（可點擊「更多信息 → 仍要執行」）。
- macOS `.dmg` / `.pkg`：內部 `.app` 做了 ad-hoc codesign，但**未用 Developer ID 簽名、未公證**，首次打開可能被 Gatekeeper 攔截（可在「系統設置 → 隱私與安全性」選擇「仍要打開」，或右鍵打開）。
- 所有官方 Release 附件均附帶 `SHA256SUMS.txt` 與 `release-manifest.json`，強烈建議用戶下載後核對哈希：

```bash
# macOS / Linux
shasum -a 256 -c SHA256SUMS.txt

# Windows PowerShell 单个文件核对
(Get-FileHash .\zilt-1.0.1-setup.exe -Algorithm SHA256).Hash.ToLower()
```

## 3. 自動更新與差分回滾

Zilt 更新器的核心能力：

1. **ed25519 簽名驗證 + SHA-256 完整性校驗**：補丁或安裝包在應用前必須通過密碼學校驗。
2. **二進制差分更新**：基於 `bsdiff` 類二進制補丁生成與應用。Windows / Linux 支援差分更新 + 健康檢查回滾；macOS 裸可執行文件差分已支援，**`.app` 整束更新採用全量 staging**（因為整束簽名無法做局部差分替換）。
3. **健康檢查與自動回滾**：新版本首次啟動需通過健康確認；若啟動異常退出或失敗，自動回滾到上一個可用版本。
4. **自動重啟（`auto_restart`）**：macOS 上通過分離的重啟 helper 進程等待舊進程退出後拉起新二進制；非零退出時執行 staged 回滾。
5. **免費分發後端**：更新源可以直接指向 **GitHub Releases**（靜態 JSON manifest + Release 附件 URL），用戶用 Zilt 開發的應用無需自建更新服務器。

更詳細的流水線組成、簽名密鑰矩陣與驗收記錄請參考倉庫中的 [RELEASE_PIPELINE.md](https://github.com/WindChenhy/zilt/blob/main/docs/RELEASE_PIPELINE.md)。
