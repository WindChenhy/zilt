# 命令與前後端 IPC

Zilt 的前後端通信通過注入到頁面的全局對象 `window.zilt` 完成，傳輸層直接複用各平臺系統 WebView 的原生消息通道（WebView2 `chrome.webview`、WKWebView `WKScriptMessageHandler`、WebKitGTK script message handler），不依賴本機 TCP 端口。

## 1. 在 Zig 中定義命令

在專案的 `src/commands.zig` 中導出的 `pub fn` 會自動成為前端可調用的命令。第一個參數為 `zilt.Context`，第二個參數為描述入參的匿名結構體，返回值可以是結構體、標量或 `void`（帶 `!` 錯誤聯合體表示可失敗）。

```zig
const std = @import("std");
const zilt = @import("zilt");
const Context = zilt.Context;

pub fn greet(ctx: Context, args: struct { name: []const u8 }) !struct { message: []const u8 } {
    return .{ .message = try std.fmt.allocPrint(ctx.allocator, "Hello, {s}! (from Zig)", .{args.name}) };
}

pub fn notifyMe(ctx: Context, args: struct { title: []const u8, body: []const u8 }) !void {
    ctx.notify(args.title, args.body);
}

pub fn pickFile(ctx: Context, args: struct {}) !struct { path: ?[]const u8 } {
    _ = args;
    const p = try ctx.openFile(ctx.allocator, .{ .title = "选择文件" });
    return .{ .path = p };
}
```

`src/main.zig` 通過 `zilt.Config` 掛載命令表、事件表與 ACL：

```zig
const config: zilt.Config = .{
    .commands = app.commands,
    .events = app.events,
    .assets = &app.assets,
    .security = app.security,
    .app_id = meta.app_id,
    .title = "My Zilt App",
    .width = 1000,
    .height = 700,
    .url = "https://zilt.app/index.html",
    .close_to_tray = true,
    .single_instance = true,
};
try zilt.run(config);
```

## 2. 生成 TypeScript 綁定

在專案根目錄執行：

```sh
zig build gen
```

該命令根據 Zig 函數簽名自動生成 TypeScript 調用包裝（輸出目錄由專案 `build.zig` 配置，預設 `frontend/bindings/`）和權限能力清單，前端可直接 import 獲得編譯期類型檢查。你也可以在執行時調用 `window.zilt.commands.metadata()` 獲取命令元數據。

## 3. 前端調用與事件

### 調用後端命令

```js
const res = await window.zilt.invoke('greet', { name: 'Zilt' });
console.log(res.message); // "Hello, Zilt! (from Zig)"
```

`invoke(method, args)` 返回標準 `Promise`：後端成功返回時 resolve，後端返回錯誤或 ACL 拒絕時 reject。

### 事件收發

```js
// 订阅菜单事件；on 返回取消订阅函数
const unlistenMenu = window.zilt.on('menu', (payload) => {
  console.log('菜单项被点击:', payload.id);
});

// 前端向后端发送自定义事件
window.zilt.emit('myEvent', { value: 42 });

// 不再需要时取消监听，避免闭包泄漏
unlistenMenu();
```

## 4. 內置命名空間（無需手寫 Zig 命令即可使用）

除了你自定義的命令，`window.zilt` 還內置了常用桌面與系統 API（調用是否放行同樣受 ACL capability 約束）：

| 命名空間 / 方法 | 作用 |
|---|---|
| `window.zilt.window.*` | 多窗口創建、最小化/最大化/關閉、焦點控制、窗口信息查詢（含 `partition` 分區參數） |
| `window.zilt.startDragging()` | 觸發窗口拖拽（配合自定義無邊框標題欄） |
| `window.zilt.windowState.get() / save()` | 窗口位置尺寸持久化與恢復 |
| `window.zilt.http.request(opts)` | 後端代理 HTTP 請求（Promise 異步返回，不卡 UI 線程） |
| `window.zilt.opener.openUrl / openPath / reveal` | 用系統預設程序打開鏈接/路徑，或在文件管理器中定位 |
| `window.zilt.plugins.*` | 插件狀態查詢、重啟、設置讀寫與執行時權限管理 |
| `window.zilt.log(level, msg)` | 向前端控制檯/應用日誌寫入日誌 |

> 完整內置接口清單以源碼 `src/zilt/ipc.zig` 中注入的 `window.zilt` 對象與 `docs/ZILT.md` 為準；不同平臺對部分能力的支援情況請查看 [平臺能力矩陣](/zh-tw/guide/platform-matrix)。

## 5. 大數據與二進制傳輸

Zilt 支援通過二進制 IPC 幀（ZBF1，32 KiB 分幀 + FNV-1a 校驗）向 JS 投遞二進制負載，由執行時自動拼裝後交給應用回調，避免單次超大消息觸頂 WebView IPC 限制。

::: info 實現邊界
當前 macOS / Linux 的二進制投遞底層仍基於分幀文本 eval（含 base64 編碼），**不是零拷貝共享記憶體通道**；Windows 有原生 `postMessage` ArrayBuffer 與 SharedBuffer 支援。對超高頻大吞吐場景建議先在目標平臺實測吞吐。
:::
