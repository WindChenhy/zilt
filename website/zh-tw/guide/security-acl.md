# 安全模型與權限 ACL 實戰

Web 技術棧桌面應用最大的攻擊面是「頁面裡的任意腳本（包括 XSS 注入或第三方 npm 依賴）都能調用原生後端」。Zilt 預設的原則是**拒絕優先（fail-closed）**：未在 ACL 中顯式允許的命令、事件發送與事件接收一律拒絕。

## 1. `Capability`：按窗口和來源精細授權

專案 `src/app_config.zig` 中的 `security.Options` 包含一組 `capabilities`，每個 `Capability` 結構體有 8 個字段（均來自 `src/zilt/security.zig`）：

```zig
pub const Capability = struct {
    name: []const u8,
    windows: []const []const u8 = &.{"main"},     // 作用的窗口 label 列表
    local: bool = true,                          // 是否作用于本地应用来源
    remote_origins: []const []const u8 = &.{},   // 额外放行的远程 origin（如 "https://docs.example.com"）
    commands: []const []const u8 = &.{},         // 可调用的命令名（支持 "*"）
    events: []const []const u8 = &.{},           // 允许 emit 发出的事件名
    receive_events: []const []const u8 = &.{},   // 允许 on 订阅接收的事件名
    scopes: []const []const u8 = &.{},           // 资源级范围（fs/shell/http pattern）
};
```

### 多窗口最小權限示例

假設你的主窗口需要完整功能，但一個彈出的「關於」窗口只需要關閉自己和打開官網鏈接，**不要給所有窗口都配 `"*"`**：

```zig
const zilt = @import("zilt");

const security: zilt.security.Options = .{
    .csp = "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'", // 收紧 CSP
    .external_links = .system_browser, // 外链默认 .deny！改成用系统浏览器打开更安全
    .capabilities = &.{
        .{
            .name = "main-full",
            .windows = &.{"main"},
            .commands = &.{ "greet", "login", "readNote", "__zilt.store", "__zilt.window" },
            .events = &.{ "frontendLog" },
            .receive_events = &.{ "menu", "hotkey", "updateInfo", "updateStaged" },
            .scopes = &.{
                "fs:appData/**",
                "fs:documents/*.txt",              // 只允许 Documents 下的 txt 文件
                "http:https://api.example.com/*",  // 只允许指定 API 域名
                "shell:git",                       // 允许拉起 git 子进程
            },
        },
        .{
            .name = "about-limited",
            .windows = &.{"about"}, // 只给 label 为 "about" 的窗口
            .commands = &.{ "__zilt.window" },
            .receive_events = &.{},
        },
    },
};
```

**命令通配符說明**：模板裡 `.commands = &.{"*"}` 是為了本地開箱即用方便而放開的。發佈給最終用戶前，強烈建議收斂為顯式命令列表（自定義命令寫函數名；內置 API 的底層路由名形如 `"__zilt.store"`、`"__zilt.fs"`、`"__zilt.window"`——它們同樣佔 `commands` 名單）。

## 2. `security.Options` 全局安全項

| 字段 | 預設值 | 作用與實戰建議 |
|---|---|---|
| `csp` | `null` | 注入頁面的 Content-Security-Policy 字符串。生產環境建議禁掉 `'unsafe-eval'`，按需收緊 |
| `headers` | `&.{}` | 給自定義協議響應附加額外 HTTP 頭（`Header{ .name, .value }`） |
| `navigation_origins` | `&.{}` | 允許頁面內跳轉（top navigation）的目標 origin 白名單 |
| `external_links` | **`.deny`** | 外部鏈接策略：`.allow` / `.system_browser` / `.deny`。**預設拒絕**；希望用戶點鏈接跳到系統瀏覽器請顯式設為 `.system_browser` |
| `capabilities` | `&.{}` | 上面的 Capability 數組 |
| `deny_commands` | `&.{}` | **顯式拒絕名單，優先級高於任何 capability 授權**（例如緊急禁用某危險命令） |
| `deny_events` | `&.{}` | 顯式拒絕的事件名，同樣優先於授權 |
| `dev_relaxed` | `false` | 開發放寬開關；正式打包建置請保持 `false` |
| `freeze_prototype` | `false` | 執行時凍結 `window.zilt` 及 `Object`/`Array`/`Function` 等內置原型，防惡意腳本做原型鏈汙染（推薦開啟） |
| `app_schemes` | `&.{}` | 應用自有自定義 scheme 白名單；`file:`、`data:` 預設一律不被視為合法本地源 |

## 3. 資源 Scope：命令能調 ≠ 什麼文件都能讀寫

只寫 `.commands = &.{"*"}` 不足以安全地開放文件與網路。Zilt 對 `fs`、`shell`、`http` 三類敏感資源提供**資源級 scope** 校驗，規則如下（對照 `src/zilt/security.zig` 實現）：

1. **Scope 語法**：統一是 `"类别:模式"` 字符串：
   - 文件系統：`"fs:appData/**"`、`"fs:documents/**"`、`"fs:documents/*.md"`（`documents`、`desktop`、`downloads` 等對應 `fs` 的 scope 根目錄）
   - 子進程 / Shell：`"shell:git"`（按可執行程序名/模式匹配）
   - HTTP 網路：`"http:https://api.example.com/*"`（按 URL 前綴通配符匹配）
2. **何時進入 scope 強制模式**：只要滿足任一條件——① 編譯期任一 capability 聲明瞭非空 `scopes`；② 存在執行時用戶授權——**所有** `fs` / `http` / `shell` 相關資源訪問就開始檢查 scope，不再無條件放行。
3. **合併規則**：編譯期 `scopes` 與執行時持久化授權取**並集**——執行時的 `grant` 是在收緊白名單之外做增量放行，而不是覆蓋。

### 前端讀寫文件被 `PermissionDenied` 拒絕怎麼辦？

典型原因：代碼寫了 `window.zilt.fs.read('note.txt', 'documents')`，但 capability 的 `scopes` 裡沒有 `"fs:documents/**"`（或文件不在允許範圍）。兩種解法：
- 靜態方案（推薦發行版用）：在 `app_config.zig` 的 `scopes` 加上 `"fs:documents/*.txt"`。
- 動態授權方案（適合編輯器類「用戶選了哪個文件就允許讀哪」）：前端通過 `window.zilt.acl` 彈權限讓用戶確認後授權，授權記錄持久化保存在 `<appData>/acl.json`，重啟後依然有效：

```js
// 查看运行时授权列表
const grants = await window.zilt.acl.list();

// 授予某类资源的访问规则（kind = 'fs' | 'shell' | 'http'）
await window.zilt.acl.grant('fs', 'documents/**');

// 撤销一条规则
await window.zilt.acl.revoke('fs', 'documents/**');
```

## 4. Isolation Pattern（隔離模式）

Zilt 的 Isolation 對齊 Tauri 的安全隔離設計：把真正的業務前端放進一個 **隨機 origin 的沙箱 iframe** 中，跨邊界發送的 `invoke` 在隔離上下文裡用 **WebCrypto AES-256-GCM** 加密簽名後封裝成 `{n, s}` 密封包，Zig 後端解密校驗通過才執行分發——**明文 invoke 會被直接拒絕**。這樣即使外層殼頁面或中間 iframe 被注入惡意腳本，也無法直接偽造後端命令調用。

開啟方式（在 `src/main.zig` 的 `zilt.Config` 中）：

```zig
// key_hex 必须是 64 个 hex 字符（32 字节密钥）。应用自行安全生成并妥善保管，
// 不要把固定密钥硬编码进公开仓库（开发测试可用 zilt-keygen 或随机生成 32 字节 hex）。
.isolation = .{ .key_hex = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff" },
```

同時 `Config.security.isolation` 與 `isolation` 選項協同工作（模板 `app_config.zig` 的 `flavor.security` 也可按 flavor 控制）。注意：開啟後跨 iframe 消息加密有少量開銷，前端自身的 `window.zilt.invoke` 會自動走 `isoSeal` 流程，業務代碼無需改動。

## 5. 插件沙箱與執行時權限策略

如果你的應用裝載第三方進程外插件，`zilt.Config` 有兩個專門的安全旋鈕：

| 配置 | 取值與預設 | 含義 |
|---|---|---|
| `plugin_sandbox` | `.auto`（預設）/ `.off` / `.strict` | `.auto` = 平臺盡力而為（施加資源限制，平臺支援時加文件系統/網路隔離），不破壞現有插件；`.strict` = 平臺沙箱能力不足就**拒絕裝載該插件**（安全要求高的環境推薦） |
| `plugin_permissions` | `.allow`（預設，兼容舊版）/ `.prompt` / `.deny` | 插件權限審批策略。裝載第三方插件建議設為 `.prompt`：敏感操作向用戶彈授權請求 |

CI、headless 或打包測試環境可用環境變量 `ZILT_PLUGIN_PERMISSIONS`（值 `allow` / `prompt` / `deny`）覆蓋 `plugin_permissions`，避免自動化測試卡在彈窗上。用戶授權持久化在 `<appData>/plugin-acl.json`。

前端可結合 `window.zilt.plugins.permissions.*` 管理插件權限（`list` / `respond` / `grant` / `revoke`），用法見 [插件體系](/zh-tw/guide/plugins)。

## 6. 安全披露與審計狀態

- 未修復漏洞**嚴禁**發公開 Issue、Discussion 或 PR，請走 [GitHub 私有 Security Advisory](https://github.com/WindChenhy/zilt/security/advisories/new)（詳見 [SECURITY.md](https://github.com/WindChenhy/zilt/blob/main/SECURITY.md)）。
- **誠實邊界**：Zilt 已完成內部深度安全審計並歸檔報告（`docs/security/`），但**獨立第三方認證外審尚未委託執行**；對合規審計有硬性要求的場景請將此納入評估。
