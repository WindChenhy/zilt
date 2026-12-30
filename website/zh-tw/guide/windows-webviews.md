# 多窗口、子 WebView 與窗口外觀實戰

Zilt 的窗口系統既能寫經典原生殼，也能做**無邊框自繪標題欄、覆蓋式標題欄、托盤彈出小窗、內嵌多 WebView 面板**（類似 VS Code 分欄預覽或 Electron BrowserView）。

## 1. 主窗口初始參數：`Config` 裡的窗口字段

在 `src/main.zig` 的 `zilt.Config` 裡可以直接配置主窗口的初始狀態：

| 字段 | 類型 / 預設 | 說明 |
|---|---|---|
| `title` / `width` / `height` | `"Zilt App"` / `900` / `640` | 初始標題與尺寸 |
| `x` / `y` | `null`（系統預設位置） | 初始屏幕座標 |
| `resizable` / `decorations` | `true` / `true` | 是否可縮放、是否保留原生邊框與標題欄 |
| `titlebar_overlay` | `false` | **覆蓋式標題欄**：客戶區鋪滿整個窗口（無原生標題欄），需配合 `data-zilt-drag-region` 拖動，四邊仍可縮放 |
| `transparent` | `false` | WebView 背景透明（配合前端透明 CSS 可透出桌面；圓角窗口常和 mask 搭配） |
| `vibrancy` | `null`（僅 macOS） | 毛玻璃材質：`.sidebar`、`.hud`、`.window`（對應 `NSVisualEffectView`） |
| `background_color` | `null`（白色） | WebView 預設背景色（`0xRRGGBB`），深色應用可設深色避免啟動白屏閃爍 |
| `always_on_top` / `skip_taskbar` | `false` / `false` | 置頂、從任務欄/Alt-Tab 隱藏 |
| `min_width` / `min_height` / `max_width` / `max_height` | `null` | 外層窗口尺寸上下限（像素） |
| `close_requested_event` | `false` | 點擊關閉時先發 `windowCloseRequested` 事件，需前端確認後再調關閉 |
| `state_key` / `persist_window_state` | `null` / `false` | 持久化窗口位置尺寸/最大化/全屏（按 `label` 保存到數據目錄） |
| `icon` | `null`（內置圖標） | 窗口與托盤預設圖標資產路徑（如 `"/app.ico"`） |

## 2. 執行時創建子窗口：`window.zilt.window.create`

```js
const win = await window.zilt.window.create({
  label: 'editor-1',                 // 窗口标签（ACL 的 windows 字段与持久化 key 都会用 label）
  title: '编辑文档',
  width: 800,
  height: 600,
  url: 'https://zilt.app/second.html', // 完整 URL；不传则用应用主 URL
  parent: 1,                         // 父窗口 id（可选）
  modal: false,                      // 是否模态
  resizable: true,
  decorations: true,
  maximized: false,
  always_on_top: false,              // 注意：见下方命名规则
  partition: 'workspace-a',          // 存储分区：Cookie/localStorage/IndexedDB 隔离
  titlebarOverlay: false,
  stateKey: 'editor-main',           // 窗口状态持久化键
  hideOnFocusLost: false,            // 失焦自动隐藏（托盘弹窗常用）
});
console.log('新窗口句柄：', win);
```

### 參數命名規則（非常重要）

- `create` 只對下列字段做了 **camelCase → snake_case** 自動映射：`userAgent`、`stateKey`、`closeRequested`、`titlebarOverlay`、`backgroundColor`、`hideOnFocusLost`、`hideOnEscape`、`preventOverflow`、`titlebarDoubleClick`、`moveDebounceMs`、`keyBindings`、`dragDrop`、`dragSource`。
- **其餘字段請直接傳 snake_case**（與 `WindowOptions` 字段名一致），例如 `always_on_top`、`min_width`、`max_height`、`skip_taskbar`、`partition`。不要憑猜測全寫 camelCase。
- 從後端 Zig 裡創建新窗口用 `ctx.newWindow(opts)`，`opts` 類型為 `zilt.ipc.WindowOptions`（字段全為 snake_case，如 `.always_on_top = true`），返回新窗口 `u32` id。

## 3. 窗口控制 API 速查（`window.zilt.window.*`）

除了 `create` 第一個參數是配置對象外，其餘窗口方法基本都是 **`(…参数, id?)`**：**最後一個可選參數 `id` 省略時操作當前窗口**（後端預設回落到 `current_window`）。

| 分類 | 方法（`id` 省略 = 當前窗口） |
|---|---|
| 查詢 | `list()`、`state(id)` |
| 顯示與焦點 | `show(id)`、`hide(id)`、`focus(id)`、`close(id)`、`destroy(id)`（直接銷燬，不等前端確認）、`app.quit()` 退出整個應用 |
| 尺寸與位置 | `setSize(w, h, id)`、`setPosition(x, y, id)`、`center(id)`、`setMinMax({ minWidth, minHeight, maxWidth, maxHeight }, id)` |
| 最大化與全屏 | `maximize(id)`、`minimize(id)`、`restore(id)`、`toggleMaximize(id)`、`fullscreen(enabled, id)`、`fullscreenOnMonitor(index, id)`、`setSimpleFullscreen(enabled, id)` |
| 屏幕與外觀 | `setScreen(index, id)`、`setTitle(text, id)`、`setIcon(path, id)`、`setTheme({ dark, captionColor, textColor, borderColor }, id)`、`setBackgroundColor`（用 `backgroundColor` 創建參數） |
| 邊框與行為 | `setDecorations(on, id)`、`setResizable(on, id)`、`setButtonState({ closable, minimizable, maximizable }, id)`、`startDragging(id)`、`startResizeDragging(edge, id)` |
| 置頂與任務欄 | `alwaysOnTop(on, id)`、`setAlwaysOnBottom(on, id)`、`skipTaskbar(on, id)`、`setAllWorkspaces(on, id)`（Linux 工作區釘住） |
| 進階精細控制 | `setShadow(on, id)`、`setFocusable(on, id)`、`setEnabled(on, id)`、`setContentProtected(on, id)`（防截屏/錄屏保護，平臺支援範圍內生效）、`setIgnoreCursorEvents(ignore, id)`（點擊穿透）、`setCursor(kind, id)`、`setCursorVisible(v, id)`、`reparent(newParentId, id)` |

### 無邊框自繪標題欄完整配方

**步驟 1**：在 `src/main.zig` 的 `Config` 裡設置（或在 `window.create` 裡對子窗口傳 `titlebarOverlay: true`）：

```zig
.decorations = false,          // 或 .titlebar_overlay = true（覆盖式，四边保留原生缩放）
.min_width = 640,
.min_height = 480,
.background_color = 0x16191f,  // 与深色背景一致，避免闪烁
```

**步驟 2**：前端 HTML/CSS 寫標題欄——**拖動區域加 `data-zilt-drag-region` 屬性**，按鈕加 `data-zilt-window`（或 JS 調用）：

```html
<style>
  .titlebar {
    display: flex; align-items: center; height: 38px;
    background: #1e222a; color: #e5e7eb; user-select: none;
  }
  /* 给整条标题栏开拖动；交互按钮本身不要加 drag-region（或覆盖） */
  .titlebar .drag-space { flex: 1; height: 100%; }
  .titlebar button { height: 38px; width: 46px; border: 0; background: transparent; color: inherit; cursor: pointer; }
  .titlebar button:hover { background: rgba(255,255,255,0.1); }
</style>

<div class="titlebar">
  <!-- 拖动把手：拖拽空白处移动窗口 -->
  <div class="drag-space" data-zilt-drag-region style="-webkit-app-region: drag;"></div>
  <button onclick="window.zilt.window.minimize()" title="最小化">—</button>
  <button onclick="window.zilt.window.toggleMaximize()" title="最大化/还原">□</button>
  <button onclick="window.zilt.window.close()" title="关闭">×</button>
</div>
```

> 也可以不自己寫 JS 點擊處理：開啟 `window.zilt.wml.enable()`（或 `<html data-zilt-wml>`）後，直接把按鈕寫成 `<button data-zilt-window="minimize">—</button>` 即可，見 [命令與 IPC 的 WML 一節](/zh-tw/guide/commands-ipc)。

## 4. 關閉前確認（攔截關閉按鈕）

想讓用戶點了關閉按鈕後先彈「有未保存更改，確定退出嗎？」：

1. `Config.close_requested_event = true`（或 `window.create({ closeRequested: true })`）。
2. 前端監聽關閉請求事件，確認後再調關閉方法：

```js
window.zilt.on('windowCloseRequested', async () => {
  const r = await window.zilt.dialog.messageBox({
    caption: '确认退出',
    text: '确定要关闭当前窗口吗？',
    kind: 'question',
    buttons: 'ok_cancel',
  });
  if (r === 'ok') {
    await window.zilt.window.close(); // 当前窗口
  }
});
```

## 5. 單窗口多子 WebView（`webviews.*`）：嵌入獨立頁面/分欄

`window.zilt.webviews` 在當前窗口內創建**獨立於主頁面之外的子 WebView**（不是 iframe！有自己的渲染進程/控制器與獨立隔離能力）：

```js
// 创建子 webview，覆盖在主页面右侧 600×400 区域（坐标相对窗口内容区）
const sub = await window.zilt.webviews.create({
  x: 300, y: 60, width: 600, height: 400,
  url: 'https://example.com',
  partition: 'login',        // 独立 Cookie/localStorage/IndexedDB；同名 partition 复用同一隔离环境
  userAgent: undefined,      // 可选自定义 UA（对应 Zig user_agent）
});

// 调整布局（窗口 resize 时由你自己同步 setBounds！）
await window.zilt.webviews.setBounds(sub.id, 400, 60, 500, 300);

// 导航、聚焦、执行脚本（返回 Promise）
await window.zilt.webviews.navigate(sub.id, 'https://example.com/docs');
await window.zilt.webviews.focus(sub.id);
const title = await window.zilt.webviews.eval(sub.id, 'document.title');

// 查询当前窗口下所有子 webview、迁移到别的窗口、移除
const all = await window.zilt.webviews.list();
await window.zilt.webviews.reparent(sub.id, 1); // 迁移到 windowId=1 的窗口
await window.zilt.webviews.remove(sub.id);
```

### 使用子 WebView 必須知道的 4 條邊界

1. **異步就緒與排隊**：`create` 立即返回 `{ id }`，底層 WebView controller 異步就緒；在就緒前調用的 `navigate` 會被框架排隊處理。
2. **事件廣播範圍**：子 webview 內可以 `invoke` 調用後端命令，但**後端 `ctx.emit` 等事件廣播主要發往主頁面**（若需要給子視圖推數據，可用 `webviews.eval` 派發前端自定義 DOM 事件，或讓子頁面主動輪詢/invoke）。macOS 上子視圖 eval 結果通過框架內部事件回傳，`webviews.eval` 已封裝成 Promise。
3. **座標與生命週期**：子 WebView 是蓋在 HTML 上面的原生視圖——**它會遮擋主頁面 DOM**（不能靠在它上面疊放普通 HTML 按鈕而不被擋住，除非留出區域或 `reparent`/隱藏），窗口縮放或移動面板時記得同步 `setBounds`。切換主窗口路由離開時記得 `remove` 清理。
4. **CDP 平臺差異**：`webviews.cdp(id, method, params)` 走獨立 CDP 會話（事件 `webviewsCdp`），**CDP 完整支援僅 Windows 提供**，macOS / Linux 子 webview 的 CDP 調用返回 `NotSupported`。`webviews.setBrowserAccelerators(id, on)` 控制子 webview 是否響應瀏覽器加速鍵。

## 6. 當前主 WebView 的執行時控制（`window.zilt.webview.*`）

```js
// 常规导航与缩放
await window.zilt.webview.reload();
await window.zilt.webview.back();
await window.zilt.webview.forward();
await window.zilt.webview.zoom(1.2);        // 缩放倍率
await window.zilt.webview.loadHTML('<h1>Hello</h1>'); // 直接加载 HTML 字符串（Wails SetHTML 风格）
await window.zilt.webview.devtools();       // 打开 DevTools（调试期神器）
await window.zilt.webview.print();          // 打印（kind 默认 'browser'）

// 运行时修改 User-Agent（下次导航生效；不传恢复默认）
await window.zilt.webview.setUserAgent('MyApp/1.0');
// 清理存储与 Cookie
await window.zilt.webview.clearStorage();
const cookies = await window.zilt.webview.getCookies('https://example.com');
```

### 窗口 `window.open` / 新窗口請求策略：`onNewWindow`

頁面裡的 `target="_blank"` 或 `window.open` 預設行為不安全，Zilt 提供可編程策略鉤子（配合 `Config.webview` 的新窗口模式使用）：

```js
// 返回或返回 Promise，值为 'deny' | 'external' | 'new_window' | 'allow'
//   'deny'       拒绝打开（缺省值；handler 抛错或返回未知值也会 fail-closed 为 deny！）
//   'external'   交给系统默认浏览器打开
//   'new_window' 新建一个应用窗口打开
//   'allow'      允许按引擎默认方式打开
const off = window.zilt.webview.onNewWindow(({ url, isUserInitiated }) => {
  if (!isUserInitiated) return 'deny';
  if (url.startsWith('https://docs.myapp.com/')) return 'new_window';
  if (url.startsWith('https://')) return 'external';
  return 'deny';
});
// 需要注销时调用 off()
```

### CDP 專屬功能（僅 Windows）

`window.zilt.webview.cdp(method, params)` 是 WebView2 的完整 Chrome DevTools Protocol 逃生艙，基於它的兩個便捷封裝——`captureScreenshot(opts)`（返回 `data:image/png;base64,...` 可直接塞進 `<img src>`）和 `setExtraHeaders(headers)`——同樣**依賴 CDP，因此僅在 Windows 可用**；跨平臺截圖請用 CLI 的 `zilt shot`（平臺覆蓋見 [平臺能力矩陣](/zh-tw/guide/platform-matrix)）。另外 `printToPdf(path)` 目前 Windows 實裝、Linux 返回不支援錯誤。
