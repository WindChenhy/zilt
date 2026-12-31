# 實戰教學：第一個完整應用

這一篇帶你在 **一個教學內** 從零做出一個能日常使用的桌面應用：**Zilt Todo（待辦清單）**。你會依序完成：

建立工程並跑起來 → 寫一個 Zig 後端命令 → 寫前端介面與資料持久化 → 接入系統托盤和全域快捷鍵 → 收緊權限 ACL → 改應用名、圖示和版本 → 打包出安裝程式。

每一步都給出**完整可複製的程式碼**，照著做即可；想深入了解某個概念時，跟著連結去對應指南。本教學所有 API 均對照 Zilt 1.0.1 原始碼與範本。

::: tip 前置條件
已完成 [快速開始 §1](/zh-tw/guide/getting-started)：裝好 **Zig 0.17.1** 與平台依賴，並在框架倉庫裡執行過一次 `zig build`（產生 `zig-out/bin/zilt` CLI）。
:::

## 第 1 步：建立專案並跑起來

在**框架倉庫根目錄**執行（`zilt new` 會從目前倉庫讀取框架原始碼與範本）：

```sh
# macOS / Linux
./zig-out/bin/zilt new ../zilt-todo -t vanilla -n zilt-todo

# Windows PowerShell / CMD
.\zig-out\bin\zilt.exe new ..\zilt-todo -t vanilla -n zilt-todo

cd ../zilt-todo      # Windows: cd ..\zilt-todo
zig build run
```

你應該看到標題為 **Zilt Todo** 的視窗彈出，頁面上有範本自帶的 `greet → Zig`、`系統通知`、`開啟檔案…` 按鈕——這就說明前端頁面、Zig 後端和 IPC 已經全部打通。

- 這裡選 `vanilla` 範本：**零建置步驟**，`frontend/` 目錄就是最終資產目錄，改完直接 `zig build run` 即可，適合先專注理解核心機制。
- 想用 Vue / React / Svelte 等框架：把 `-t` 換成對應範本名（如 `-t react-ts`），產生後先 `cd frontend && npm install`，再用 `zig build frontend` 建置前端，最後 `zig build run`；其餘步驟概念完全一致。
- 產生專案的完整檔案地圖見 [學習路徑與核心概念](/zh-tw/guide/learning-path)。

## 第 2 步：寫第一個後端命令

範本的 `src/commands.zig` 已經自帶 `greet`、`notifyMe`、`pickFile`、`exitApp` 等範例命令。現在新增一個真正用於待辦清單的命令 `todoSummary`，由 Zig 計算並回傳統計文案。

開啟 `src/commands.zig`，在檔案末尾加入：

```zig
/// 根據前端傳來的總數與已完成數，回傳一句統計文案。
/// 參數鍵名（total / done）就是前端 invoke 時 JSON 的鍵名，保持 snake_case。
pub fn todoSummary(ctx: Context, args: struct { total: u32, done: u32 }) !struct { text: []const u8 } {
    const pending = args.total -| args.done; // 飽和減法：done > total 時也不會下溢
    const text = try std.fmt.allocPrint(
        ctx.allocator,
        "共 {d} 項 · 待辦 {d} 項 · 已完成 {d} 項",
        .{ args.total, pending, args.done },
    );
    return .{ .text = text };
}
```

重點回顧（詳見 [命令與前後端 IPC](/zh-tw/guide/commands-ipc)）：

- `src/commands.zig` 裡每個 `pub fn (ctx, args) !Return` 都會自動成為前端可 `invoke` 的命令，函式名就是命令名；
- 動態字串必須用 `ctx.allocator` 配置（`std.fmt.allocPrint`），不能回傳堆疊上的暫存緩衝；
- 回傳 `!T` 時拋出的錯誤會讓前端 Promise reject；正常業務失敗更推薦回傳 `{ ok, reason }` 結構。

改完可以順手跑一下 `zig build test`（範本會跑框架與工具單測）；如果專案是 TypeScript 範本，執行 `zig build gen` 後還能在 `frontend/bindings/zilt.ts` 裡拿到帶型別的 `todoSummary(total, done)` 包裝函式。

## 第 3 步：寫前端介面與資料持久化

用下面三份檔案替換 `frontend/` 下的範本檔案。介面邏輯很簡單：輸入框新增待辦、核取方塊切換完成、刪除按鈕移除、底部顯示統計；資料用 `window.zilt.store` 持久化到應用資料目錄（重啟應用後仍在）。

### 3.1 `frontend/index.html`

```html
<!doctype html>
<html lang="zh-Hant">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Zilt Todo</title>
  <link rel="stylesheet" href="/styles.css">
</head>
<body>
  <main class="app">
    <h1>待辦清單</h1>
    <form id="form" class="row">
      <input id="input" type="text" placeholder="輸入待辦，按 Enter 新增" autocomplete="off" />
      <button type="submit">新增</button>
    </form>
    <p id="summary" class="summary"></p>
    <ul id="list" class="list"></ul>
  </main>
  <script src="/main.js"></script>
</body>
</html>
```

### 3.2 `frontend/main.js`

```js
const STORAGE_KEY = 'todos';
let todos = [];

const $ = (id) => document.getElementById(id);

async function save() {
  // store.set 會把值轉成字串保存：陣列務必先 JSON.stringify
  await window.zilt.store.set(STORAGE_KEY, JSON.stringify(todos));
}

async function render() {
  const list = $('list');
  list.innerHTML = '';
  for (const todo of todos) {
    const li = document.createElement('li');
    if (todo.done) li.className = 'done';

    const cb = document.createElement('input');
    cb.type = 'checkbox';
    cb.checked = todo.done;
    cb.addEventListener('change', async () => {
      todo.done = cb.checked;
      await save();
      render();
    });

    const text = document.createElement('span');
    text.className = 'text';
    text.textContent = todo.text;

    const del = document.createElement('button');
    del.className = 'del';
    del.textContent = '刪除';
    del.addEventListener('click', async () => {
      todos = todos.filter((t) => t.id !== todo.id);
      await save();
      render();
    });

    li.append(cb, text, del);
    list.appendChild(li);
  }
  await updateSummary();
}

async function updateSummary() {
  const total = todos.length;
  const done = todos.filter((t) => t.done).length;
  // 呼叫第 2 步寫的 Zig 命令
  const { text } = await window.zilt.invoke('todoSummary', { total, done });
  $('summary').textContent = text;
}

async function addTodo(event) {
  event.preventDefault();
  const input = $('input');
  const text = input.value.trim();
  if (!text) return;
  todos.unshift({ id: Date.now(), text, done: false });
  input.value = '';
  await save();
  render();
  // 呼叫後端命令彈系統原生通知（失敗不影響主流程）
  window.zilt.invoke('notifyMe', { title: '待辦已新增', body: text }).catch(() => {});
}

window.addEventListener('DOMContentLoaded', async () => {
  const raw = await window.zilt.store.get(STORAGE_KEY);
  try {
    todos = raw ? JSON.parse(raw) : [];
  } catch {
    todos = [];
  }
  $('form').addEventListener('submit', addTodo);
  render();
});
```

### 3.3 `frontend/styles.css`

```css
:root { color-scheme: dark; }
* { box-sizing: border-box; }
body { margin: 0; font-family: system-ui, sans-serif; background: #0b0f14; color: #e6edf3; }
.app { max-width: 560px; margin: 48px auto; padding: 0 20px; }
h1 { font-size: 24px; margin: 0 0 16px; }
.row { display: flex; gap: 8px; }
input[type="text"] {
  flex: 1; padding: 10px 12px; border-radius: 8px; font-size: 15px;
  border: 1px solid #2b3640; background: #121a23; color: inherit;
}
button {
  padding: 10px 16px; border-radius: 8px; cursor: pointer;
  border: 1px solid #2b3640; background: #16202b; color: inherit;
}
button:hover { border-color: #3d4d5c; }
.summary { color: #8b98a5; font-size: 13px; min-height: 18px; }
.list { list-style: none; padding: 0; margin: 12px 0 0; display: flex; flex-direction: column; gap: 8px; }
.list li {
  display: flex; align-items: center; gap: 10px; padding: 10px 12px;
  border: 1px solid #223040; border-radius: 10px; background: #101822;
}
.list li .text { flex: 1; }
.list li.done .text { text-decoration: line-through; color: #6e7b89; }
.list .del { padding: 4px 10px; font-size: 12px; }
```

保存後回到終端機執行 `zig build run`（前端改動無需額外建置步驟，`vanilla` 範本的 `frontend/` 會被直接內嵌進二進位）。試試新增幾條待辦、勾選、刪除，然後關閉應用再啟動——資料還在。

> 為什麼 `store` 可以直接呼叫？因為它屬於 Zilt 的[內建能力](/zh-tw/guide/data-storage-network)：前端呼叫 `window.zilt.store.*` → 後端寫入應用資料目錄的 `store.json`，不需要你在 Zig 裡寫任何膠水程式碼。其它常用內建能力（`fs`、`sql`、`http`、`dialog` 等）用法見 [資料儲存、檔案與網路](/zh-tw/guide/data-storage-network)。

## 第 4 步：接入托盤、全域快捷鍵與原生通知

現在把應用變成「常駐托盤的小工具」：

- 關視窗不退出，縮到系統托盤（範本已預設 `.close_to_tray = true`）；
- 右鍵托盤選單可以「顯示主視窗」或「退出」；
- 在任意程式裡按 `Ctrl+Shift+N` 把待辦應用喚回前景並聚焦輸入框。

### 4.1 修改 `src/main.zig` 的 `Config`

把 `main.zig` 裡的 `config` 改成下面這樣（新增 `tray.menu` 與 `hotkeys`）：

```zig
pub fn main() !void {
    const config: zilt.Config = .{
        .commands = app.commands,
        .events = app.events,
        .assets = &app.assets,
        .security = app.security,
        // 執行時身份與打包中繼資料同源（資料目錄/單實例均由此派生）
        .app_id = meta.app_id,
        .single_instance_key = meta.single_instance_key,
        .title = comptime std.fmt.comptimePrint("{s}", .{meta.app_name}),
        .width = 1000,
        .height = 700,
        .url = "https://zilt.app/index.html",
        .tray = .{
            .tooltip = comptime std.fmt.comptimePrint("{s}", .{meta.app_name}),
            .menu = &.{
                .{ .label = "顯示主視窗", .id = "show-main" },
                .{ .label = "退出", .id = "quit-app" },
            },
        },
        .hotkeys = &.{
            // key 編譯期校驗：僅支援 "A"-"Z"、"0"-"9"、"F1"-"F12"
            .{ .id = "quick-add", .key = "N", .ctrl = true, .shift = true },
        },
        .close_to_tray = true,
        .single_instance = true,
    };
    try zilt.run(comptime flavor.window.apply(config));
}
```

### 4.2 在 `frontend/main.js` 末尾加入事件監聽

托盤選單點擊和全域熱鍵都透過事件通知前端（`menu` 事件的 `id` 就是選單項宣告的 `id`）：

```js
// 托盤選單 / 頂部選單列葉子項點擊都會觸發 'menu' 事件
window.zilt.on('menu', async (e) => {
  if (e.id === 'show-main') {
    await window.zilt.window.show();
    await window.zilt.window.focus();
  } else if (e.id === 'quit-app') {
    await window.zilt.invoke('exitApp', {});
  }
});

// 全域快捷鍵觸發 'hotkey' 事件
window.zilt.on('hotkey', (e) => {
  if (e.id === 'quick-add') {
    document.getElementById('input').focus();
  }
});
```

再執行 `zig build run` 驗證：

1. 點擊視窗關閉按鈕 → 視窗消失但應用仍在托盤；
2. 右鍵托盤圖示 → 出現「顯示主視窗」和「退出」；
3. 按 `Ctrl+Shift+N` → 視窗從托盤彈出並聚焦輸入框（若被系統或其他軟體佔用會註冊失敗，換一個組合即可）；
4. 新增一條待辦 → 右下角出現系統原生通知。

更多托盤附著彈窗、動態選單、右鍵內容選單、深連結與檔案關聯、單實例參數轉發，見 [托盤、選單、快捷鍵與深連結](/zh-tw/guide/menus-tray-hotkeys)。

## 第 5 步：收緊權限 ACL

範本為了開箱即用，在 `src/app_config.zig` 裡給主視窗放了 `"*"`（允許呼叫所有命令、收發所有事件）。**發佈前應該收斂為顯式白名單**——這正是 Zilt [預設 fail-closed 安全模型](/zh-tw/guide/security-acl) 的用法。

把 `src/app_config.zig` 的 `base_security` 改成：

```zig
const base_security: zilt.security.Options = .{ .capabilities = &.{.{
    .name = "main-local",
    .windows = &.{"main"},
    .commands = &.{
        // 自訂命令（src/commands.zig 裡的 pub fn 名）
        "todoSummary",
        "notifyMe",
        "exitApp",
        // 前端用到的內建能力底層路由（查不到名字時用 window.zilt.commands.metadata()）
        "__zilt.store",
        "__zilt.window",
    },
    .events = &.{},                 // 前端沒有 emit 事件給後端
    .receive_events = &.{ "menu", "hotkey" }, // 允許前端 on 訂閱的事件
}} };
```

保持 `pub const security: zilt.security.Options = flavor.security.apply(base_security);` 不變。重新 `zig build run` 驗證：新增/勾選/刪除待辦、托盤選單、快捷鍵都應正常。

::: warning 碰到 `PermissionDenied`？
- 報錯說明某個能力沒在白名單裡：檢查 `.commands` / `.receive_events` / `.events`；
- 內建能力的底層路由名形如 `__zilt.store`、`__zilt.fs`、`__zilt.window`、`__zilt.dialog`，它們同樣佔 `.commands` 名單；
- 檔案、HTTP、子行程還需要資源級 `scopes`（如 `fs:documents/**`、`http:https://api.example.com/*`、`shell:git`），見 [安全模型與權限 ACL](/zh-tw/guide/security-acl)。
:::

## 第 6 步：換成你自己的應用名、圖示與版本

編輯 `src/project.zig`：

```zig
pub const app_name = "Zilt Todo";
pub const publisher = "Your Name";
pub const version = "0.1.0";
pub const app_id = "com.example.ziltodo";   // 影響資料目錄與單實例標識
pub const exe_name = "zilt-todo.exe";      // Windows 可執行檔名
pub const icon: ?[]const u8 = "frontend/app.ico"; // null = 內建 Zig 圖示
```

準備一張正方形 PNG（建議 256×256 或更大），用 `zilt` CLI 產生多尺寸 `.ico`（避免 Windows 工作列/安裝器圖示模糊）：

```sh
# zilt 為框架倉庫 `zig build` 後產生在 zig-out/bin/ 的 CLI
zilt icon assets/logo.png -o frontend/app.ico --sizes 16,32,48,256
```

重新 `zig build run` 後，標題、工作列/托盤圖示、Windows 可執行檔資源都會換成你的圖示（字體/顏色想調繼續改 CSS 即可）。

> 想讓開發版與正式版用不同應用名、不同資料目錄和更新頻道？`zilt.dev.json` / `zilt.beta.json` / `zilt.prod.json` 與 `zilt.config.json` 的 flavor 機制會按環境覆寫 `app_name` / `app_id` / `update_channel`，詳見 [快速開始](/zh-tw/guide/getting-started)。

## 第 7 步：打包發佈

確認 `zig build run` 一切正常後，在專案根目錄執行：

```sh
# Windows：產出 dist/<名稱>.zip 可攜包 + dist/<名稱>-setup.exe NSIS 安裝程式
zig build bundle

# Linux：產出 .deb、AppDir、squashfs、flatpak 目錄、rpm spec、AppImage 建置腳本等到 dist/
zig build pack
```

- 產物預設輸出到專案根的 `dist/`（Linux 可用環境變數 `ZILT_PACK_OUT=<目錄>` 修改）；
- 打包使用 ReleaseSafe 建置，Windows 產物為 GUI 子系統（執行時不會彈出主控台視窗）；
- macOS 的 Universal `.app` / DMG / 公證 / MAS 流程，以及各平台程式碼簽章、自動更新器設定與金鑰產生，見 [打包、簽章與自動更新](/zh-tw/guide/packaging-updates)；
- 安裝程式未做商業簽章時可能觸發 Windows SmartScreen / macOS Gatekeeper 提示，處理方式見 [常見問題與疑難排解](/zh-tw/guide/faq)。

## 第 8 步：接下來可以做什麼

你已經走完了一個 Zilt 桌面應用的完整閉環。下一步按興趣選一個方向繼續：

- **加一個更新器**：讓你的 Todo 支援從 GitHub Releases 檢查更新、驗簽、差分下載與失敗回滾 → [打包、簽章與自動更新](/zh-tw/guide/packaging-updates)
- **做無邊框標題列 / 多視窗 / 子 WebView 分欄** → [多視窗、子 WebView 與視窗外觀實戰](/zh-tw/guide/windows-webviews)
- **換成 Vue / React / Svelte + TypeScript 綁定** → [快速開始](/zh-tw/guide/getting-started)、[命令與前後端 IPC](/zh-tw/guide/commands-ipc)
- **把 Todo 能力暴露給 AI Agent（MCP）**：你在 `commands.zig` 寫的 `todoSummary` 等函式會自動成為 MCP 工具 → [行動端、MCP 與偵錯](/zh-tw/guide/mobile-mcp-agent)
- **做 iOS / Android 行動版** → [行動端、MCP 與偵錯](/zh-tw/guide/mobile-mcp-agent)
- **寫外掛擴充宿主** → [外掛體系](/zh-tw/guide/plugins)
- **查 API 名稱、設定欄位、事件清單** → [API 速查與設定手冊](/zh-tw/guide/api-cheatsheet)

遇到報錯先查 [常見問題與疑難排解](/zh-tw/guide/faq)，還沒解決就到 [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) 提問（別忘了附上 `zilt doctor` 輸出和最小重現）。
