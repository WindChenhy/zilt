# 打包、簽名與自動更新實戰

Zilt 把打包腳本、安裝包元數據生成、密鑰生成、差分包製作和更新驗籤/回滾直接做進了倉庫的建置與工具鏈，不需要再配 electron-builder / Tauri bundler 之類的重型外部工具。

## 1. 打包命令與目標選擇

| 命令 | 適用平臺與產物 | 說明 |
|---|---|---|
| `zig build bundle` | Windows：產出 `zip` 便攜包 + NSIS `setup.exe` 安裝器 | Windows 本地快速打包常用入口 |
| `zig build pack` | 跨平臺打包編排：`ZILT_PACK_TARGET` 可選 `msi` / `macos` / `appimage` / `deb` / `rpm` / `sign` | Linux 生成 `.deb`/`.rpm`/AppImage；macOS 走 `.app` + DMG 腳本編排 |
| `bash scripts/macos/bundle.sh` | macOS：Universal `.app`（x86_64 + arm64 雙 slice）+ `.dmg` | 顯式交叉建置兩個 slice 後 `lipo -create`，不依賴 runner 宿主架構 |
| `bash scripts/macos/bundle-mas.sh` | macOS：Mac App Store `.pkg` | 需要 MAS 專用證書配置 |

打包輸出目錄可用環境變量 `ZILT_PACK_OUT` 覆蓋（預設寫到 `.zilt-out/` 下，各腳本頭部註釋有寫具體目錄）。

### 圖標、隨包資源與外部二進制（sidecar）

都在 `src/project.zig` 裡聲明（詳見 [快速開始：配置文件都在哪](/zh-tw/guide/getting-started)）：

- **圖標**：先用 CLI 把 PNG 轉成多尺寸 `.ico`（避免 Windows 任務欄/安裝器圖標模糊），再把路徑填到 `project.zig` 的 `pub const icon`：
  ```sh
  zilt icon assets/logo.png -o frontend/app.ico --sizes 16,32,48,256
  ```
- **resources**：目錄整樹複製、文件原樣複製，隨安裝器分發到 `<安装目录>/resources/...`。
- **external_bin**：把外部命令行工具（如 `ffmpeg`）按 `<项目根>/bin/<name>-<target-triple>[.exe]` 命名放入 `bin/`（triple 如 `x86_64-windows-gnu`、`x86_64-linux-gnu`），並把名字加進 `external_bin` 數組。打包後它落在主程序 `exe` 旁邊，用 `window.zilt.process.spawn({ id, argv: ['绝对路径', ...] })` 調用（配合 `shell:` ACL）。

## 2. 代碼簽名與公證（如實說明當前狀態）

### 使用你自己的證書

- **Windows**：通過 CI secrets 或本地簽名步驟配置簽名證書。未配置時生成的 `setup.exe` 為未簽名狀態，用戶首次執行可能看到 SmartScreen 提示（需手動點「更多信息 → 仍要執行」）。
- **macOS**：設置 `ZILT_MACOS_CODESIGN_IDENTITY` 為你的 `Developer ID Application: ...` 證書名，`codesign.sh` 就會用它籤 `.app`；**未配置或環境變量為空字符串時自動回退到 ad-hoc 簽名（`-`）**。公證通過 `notarize.sh` 讀取 `APPLE_ID` 等變量調用 `xcrun notarytool`。
- **MAS `.pkg`**：需要 Apple Distribution / Mac App Distribution 安裝器證書身份，與 Developer ID 分開配置。

### Zilt 官方 Release v1.0.1 的簽名狀態

官方倉庫目前**未配置商業簽名證書 secrets**，因此官方 Release 的附件狀態為：

- Windows `setup.exe`：**未簽名**（可能觸發 SmartScreen）。
- macOS `.dmg` / `.pkg`：內部 `.app` 做了 ad-hoc codesign，但**未用 Developer ID 簽名、未公證**（Gatekeeper 攔截時右鍵打開，或「系統設置 → 隱私與安全性 → 仍要打開」）。
- 所有官方 Release 附件附帶 `SHA256SUMS.txt` 與 `release-manifest.json`。給用戶的首屏下載指引應包含哈希核對：

```bash
# macOS / Linux 一键核对全部附件
shasum -a 256 -c SHA256SUMS.txt

# Windows PowerShell 核对单个文件
(Get-FileHash .\zilt-1.0.1-setup.exe -Algorithm SHA256).Hash.ToLower()
```

## 3. 自動更新器：`Config.update` 配置

Zilt 更新器支援**全量包 + 二進制差分包（patch）**，所有更新包都經過 **ed25519 簽名驗證 + SHA-256 哈希複核**，並支援健康檢查失敗自動回滾。

在 `src/main.zig` 的 `Config` 中配置 `update`：

```zig
.update = .{
    .manifest_url = "https://updates.example.com/myapp/stable.json", // 普通模式：直接指向 JSON 清单
    .public_key_hex = "<64 个十六进制字符的公钥>",                    // 32 字节公钥 hex（由 zilt-keygen 生成）
    .current_version = "1.0.0",                         // 当前应用版本字符串（用于版本比较），每次发版同步更新
    .exe_name = "my-app.exe",                     // 更新包内 exe 文件名（Windows 更新可执行程序用）
    .auto_restart = false,                        // false：暂存完成后发 updateStaged 事件，由你决定何时重启
    .channel = "stable",                          // 'stable' | 'beta'；beta 通道同时接受 stable 清单！
    .github_repo = "my-org/my-app",               // 可选：启用 GitHub Releases provider
    .check_interval_min = 60,                     // 可选：周期后台检查间隔（分钟）；null = 仅启动时检查一次
},
```

### 兩種清單來源模式

1. **普通靜態 URL 模式**：`manifest_url` 指向一個 JSON 文件，內容結構如下（字段與更新器解析一致）：
   ```json
   {
     "version": "1.2.0",
     "notes": "修复若干问题，提升启动速度",
     "pub_date": "2026-12-30T12:00:00Z",
     "url": "https://updates.example.com/myapp-1.2.0.bin",
     "sha256": "<安装包 sha256 hex>",
     "signature": "<ed25519 签名 hex>"
   }
   ```
2. **GitHub Releases 模式（零服務器推薦）**：設置 `github_repo = "owner/repo"` 後，更新器 `check` 會先請求 GitHub 的 `releases/latest` 接口，讀取並解析 Release 附件中名為 **`zilt-manifest.json`** 的資產作為實際清單 URL（`manifest_url` 此時作為回退）。這樣你每次發版只需把打包好的 `zilt-manifest.json` 和更新包上傳到 GitHub Release 即可，**不需要自己買服務器**。
   - 用戶選擇「跳過此版本」的版本號會記錄在 `skipped.json`。
   - `channel` 為 `"beta"` 時同時接受 stable 和 beta 通道的更新。

## 4. 前端更新 UI 完整代碼（帶進度與失敗提示）

更新流程在後臺異步推進，各階段通過事件通知前端（以下事件名均來自框架後端源碼）：

| 事件名 | Payload | 時機 |
|---|---|---|
| `updateInfo` | `{ version, notes }` | 檢測到新版本、開始下載前 |
| `updateStaged` | `{ version }` | 下載、驗籤並**暫存成功**（尚未重啟生效） |
| `updaterFailed` | `{ stage, err }` | 更新失敗；`stage` 為 `"check"` / `"download"` / `"stage"`，`err` 為具體錯誤原因 |

完整前端交互示例（假設 `auto_restart = false`）：

先在 `src/commands.zig` 加一個「立即重啟應用更新」的命令給前端調：

```zig
pub fn applyUpdateNow(ctx: zilt.Context, args: struct {}) void {
    _ = args;
    ctx.restartToApply(); // 切换到已 staged 的新版本并重启
}
```

前端監聽與觸發：

```js
let pendingVersion = null;

window.zilt.on('updateInfo', (m) => {
  pendingVersion = m.version;
  // 在这里弹出你的非阻塞 UI 提示：「发现新版本 1.2.0：…，正在后台下载」
  console.log('发现新版本：', m.version, m.notes);
});

window.zilt.on('updateStaged', (m) => {
  // 下载验签完成并已就绪：弹确认框让用户选择立即重启还是稍后
  const btn = document.querySelector('#restart-to-update-btn');
  if (btn) {
    btn.style.display = 'block';
    btn.textContent = `重启以升级到 v${m.version}`;
    btn.onclick = () => window.zilt.invoke('applyUpdateNow', {});
  }
});

window.zilt.on('updaterFailed', (e) => {
  console.error(`更新在 ${e.stage} 阶段失败：`, e.err);
  // 如为网络原因可稍后用 window.zilt.updater.check() 手动重试
});

// 手动检查更新（例如「设置 → 关于 → 检查更新」按钮）
document.querySelector('#check-update-btn')?.addEventListener('click', async () => {
  await window.zilt.updater.check();
});

// 查询当前更新器配置与状态
const info = await window.zilt.updater.info();
```

### 差分補丁、簽名與回滾機制

- **差分生成與應用**：差分包使用框架自研補丁格式（`zilt.patch`），小版本二進制變更補丁可以遠小於整包。Windows / Linux 支援差分更新 + 健康檢查回滾；macOS 支援**裸可執行文件差分**，但**整個 `.app` 包更新採用全量 staging**（因為 macOS 對整個 bundle 做簽名，不能局部替換文件而不破壞簽名）。
- **暫存與回滾**：更新先下載/應用到 staged 暫存區，驗證無誤才切換；`auto_restart` 下 macOS 會分離一個重啟 helper 進程，等舊進程退出後拉起新二進制，若新進程異常退出（非 0）則執行回滾恢復舊版本。
- **執行時手動重啟**：除 `ctx.restartToApply()` 外，前端也可調用 `window.zilt.app.restart()` 重啟整個應用（普通重啟，不走版本切換）。

## 5. 發佈方如何生成密鑰、簽名和差分包

框架 `zig build` 在 Windows / Linux 分支會安裝三個命令行工具到 `zig-out/bin/`：

| 工具 | 用法（源碼中驗證的接口） |
|---|---|
| `zilt-keygen` | 直接執行，向 stdout 輸出兩行：`PUBLIC_KEY_HEX=<64hex>` 和 `SECRET_KEY_HEX=<64hex>`。公鑰填進 `Config.update.public_key_hex`，**私鑰務必離線保密保存** |
| `zilt-sign` | 通過環境變量傳參：`ZILT_SIGN_FILE=<待签名文件路径>`、`ZILT_SIGN_KEY=<64hex 私钥>`，執行後輸出 ed25519 簽名 hex（寫入清單 `signature` 字段） |
| `zilt-diff`（或在框架根 `zig build diff`） | 通過環境變量傳參：`ZILT_DIFF_OLD=<旧二进制>`、`ZILT_DIFF_NEW=<新二进制>`、`ZILT_DIFF_OUT=<输出补丁路径>`，生成二進制差分補丁 |

```bash
# 生成一对密钥
./zig-out/bin/zilt-keygen

# 给打包产物签名
ZILT_SIGN_FILE=./dist/my-app.bin ZILT_SIGN_KEY=<私钥hex> ./zig-out/bin/zilt-sign

# 生成旧版→新版的差分补丁
ZILT_DIFF_OLD=./old/my-app.bin ZILT_DIFF_NEW=./new/my-app.bin ZILT_DIFF_OUT=./patches/1.1.0-to-1.2.0.patch ./zig-out/bin/zilt-diff
```

CI 自動化發佈（簽名校驗、Release 資產聚合、`SHA256SUMS` / `release-manifest.json` 生成）可以直接參考框架倉庫現成的 [`scripts/release-signing.mjs`](https://github.com/WindChenhy/zilt/blob/main/scripts/release-signing.mjs)、[`scripts/release-assets.mjs`](https://github.com/WindChenhy/zilt/blob/main/scripts/release-assets.mjs) 與 [`docs/RELEASE_PIPELINE.md`](https://github.com/WindChenhy/zilt/blob/main/docs/RELEASE_PIPELINE.md)。Zilt 框架自己就是用這套流水線發 GitHub Release 的。

## 6. 更新 CLI 工具本身：`zilt self-update`

連 `zilt` CLI 自己都支援走同一套 ed25519 驗籤 + 原子替換（保留 `.zilt-old` 備份）的更新機制：

```sh
zilt self-update --manifest https://example.com/zilt-cli.json --pubkey <64hex公钥> \
  [--github owner/repo] [--channel stable|beta] [--exe-name <name>]
```
