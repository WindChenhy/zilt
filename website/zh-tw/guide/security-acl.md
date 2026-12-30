# 安全模型與權限 ACL

Web 技術棧桌面框架最大的攻擊面來自「頁面內的任意 JS 都能調用原生後端接口」。Zilt 的預設模型是：**未在 ACL 中顯式授權的命令、事件訂閱與事件接收一律拒絕。**

## 1. Capability 白名單

在專案的 `src/app_config.zig` 中通過 `zilt.security.Options` 聲明窗口/來源對應的權限能力：

```zig
const zilt = @import("zilt");

const base_security: zilt.security.Options = .{
    .capabilities = &.{
        .{
            .name = "main-local",
            .commands = &.{"greet", "pingBackend", "__zilt.window"},
            .events = &.{"menu", "hotkey"},
            .receive_events = &.{"menu", "hotkey"},
        },
    },
};

pub const security = base_security;
```

- `name`：能力集標識名。
- `commands`：允許調用的命令列表（模板預設 `"*"` 僅為本地開發便利，**上架分發建議收斂為顯式列表**）。
- `events`：前端允許通過 `emit` 發送的事件名。
- `receive_events`：前端允許通過 `on` 訂閱並接收的事件名。

模板預設同時疊加了 `zilt.config.json` 中對應 flavor 的安全補丁（`flavor.security.apply`），因此 `dev` / `prod` 環境可以擁有不同權限範圍。

## 2. 遠程內容與 Isolation Pattern

- 加載遠程 URL（非應用內嵌資產來源）時，預設不繼承本地頁面的高權限 capability。
- Zilt 實現了類似 Tauri 的 **Isolation Pattern**：將不受信任的前端代碼隔離在沙箱 iframe 中，跨邊界消息由獨立隔離上下文簽名（sealed payload）後再轉發給後端，降低 XSS 後直接驅動原生接口的風險。

## 3. 插件執行時權限

進程外插件在執行敏感操作（文件系統、通知、網路、Shell 等）時會觸發權限檢查，用戶授權記錄持久化保存在應用數據目錄的 `plugin-acl.json`。前端可以在設置界面中查詢和管理授權：

```js
// 查看当前待处理与已授予的权限
const perms = await window.zilt.plugins.permissions.list();

// 响应一次权限申请弹窗
await window.zilt.plugins.permissions.respond(id, true, { remember: true });

// 手动授予或撤销某插件的权限（kind + pattern 规则）
await window.zilt.plugins.permissions.grant('my-plugin', 'fs', 'read:$HOME/Documents/*');
await window.zilt.plugins.permissions.revoke('my-plugin', 'fs', 'read:$HOME/Documents/*');
```

## 4. 供應鏈與更新驗籤

- 差分更新與全量更新均校驗 **ed25519 簽名**與 **SHA-256 哈希**，應用前再次核對目標文件哈希。
- 官方維護多源插件 registry 索引，插件包安裝前校驗哈希與來源策略。

## 5. 安全披露紀律

發現安全漏洞時，**請勿創建公開 Issue、Discussion 或 PR**：

- 報告渠道：[GitHub 私有安全公告](https://github.com/WindChenhy/zilt/security/advisories/new)
- 詳細規則與響應時間目標：[SECURITY.md](https://github.com/WindChenhy/zilt/blob/main/SECURITY.md)

> **審計狀態如實說明**：Zilt 已完成內部深度安全審計並歸檔報告（見倉庫 `docs/security/`），但**獨立第三方商業安全外審目前尚未委託與執行**。對安全合規有硬性要求的生產環境請將此因素納入評估。
