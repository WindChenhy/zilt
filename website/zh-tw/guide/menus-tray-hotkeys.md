# 托盤、菜單、快捷鍵、深鏈接與單實例

桌面應用區別於網頁的核心體驗——**駐留托盤、原生菜單欄、全局熱鍵喚起、URL Scheme / 雙擊文件喚起**——Zilt 都提供了聲明式配置和執行時 API 兩套入口。

## 1. 系統托盤與「托盤附著彈窗」（類微信/小工具形態）

很多工具類應用想要的效果是：**點托盤圖標彈出一個小面板，鼠標移開自動隱藏；右鍵托盤圖標彈出設置菜單；點窗口關閉按鈕不退出而是縮回托盤。**

### 方式 A：菜單式托盤（最通用）

在 `src/main.zig` 的 `Config` 中：

```zig
.tray = .{
    .tooltip = "我的工具",
    .icon = "/tray.ico", // 可选；不填则用 Config.icon
    .menu = &.{          // 右键托盘弹出的菜单，复用 MenuItem 结构
        .{ .label = "显示主窗口", .id = "show-main" },
        .{ .label = "-" }, // label 为 "-" 是分隔线
        .{ .label = "退出", .id = "quit-app", .accel = "Ctrl+Q" },
    },
},
.close_to_tray = true, // 点关闭按钮隐藏到托盘而非退出（需启用 tray）
```

前端監聽菜單點擊（**托盤菜單和頂部菜單欄的葉子項點擊都觸發 `'menu'` 事件**，靠 `id` 區分）：

```js
window.zilt.on('menu', (e) => {
  switch (e.id) {
    case 'show-main':
      window.zilt.window.show();
      window.zilt.window.focus();
      break;
    case 'quit-app':
      window.zilt.app.quit(0);
      break;
  }
});
```

執行期動態改托盤圖標與提示：

```js
await window.zilt.tray.setTooltip('新状态：空闲');
await window.zilt.tray.setIcon('/tray-busy.ico');
await window.zilt.tray.setDarkIcon('/tray-dark.ico'); // 暗色主题专用托盘图标（null 恢复亮色）
```

### 方式 B：附著窗口托盤（`attach_window`，左鍵彈面板、右鍵菜單）

設置 `tray.attach_window` 為某個窗口的 `label` 後，左鍵點擊托盤圖標會 toggle 該窗口顯示/隱藏，右鍵仍彈 `tray.menu`：

```zig
// src/main.zig：配合窗口配置一起写
// 注意：附着小窗一般是独立创建的隐藏窗口（带 hideOnFocusLost），
// 或者在 window.create 里把窗口 label 设为一致。
```

前端側把對應小窗提前建好並隱藏（或者用小窗專屬 `hideOnFocusLost` 參數實現點別處自動收起）：

```js
await window.zilt.window.create({
  label: 'tray-popup',
  title: '',
  width: 360,
  height: 480,
  decorations: false,        // 无边框小面板
  skip_taskbar: true,        // 不在任务栏显示
  resizable: false,
  hideOnFocusLost: true,     // 失焦自动隐藏，获得系统弹窗体验
  visible: false,            // 先隐藏，等用户点托盘再弹
});
```

::: info 平臺實現細節
macOS 在 attach 模式下不把菜單直接掛在 `NSStatusItem.menu`（否則左鍵會被原生菜單吞掉），而是 button 監聽 `trayAttachAction:` 做左鍵 toggle、右鍵 `popUpStatusItemMenu:` 彈菜單，插件往托盤菜單注入的項保存在框架自持的 `tray_menu` 中。Windows 端同理支援左鍵顯示/隱藏窗口、右鍵托盤菜單。
:::

## 2. 原生菜單欄與動態菜單（`menu`）

### 靜態菜單欄與 `MenuItem` 字段

在 `Config.menu` 傳入樹形數組。菜單欄的頂級項是帶子菜單 `items` 的 `MenuItem`，葉子項需有 `id` 用於事件分發：

```zig
.menu = &.{
    .{ .label = "文件", .items = &.{
        .{ .label = "新建", .id = "file.new", .accel = "Ctrl+N" },
        .{ .label = "打开…", .id = "file.open", .accel = "Ctrl+O" },
        .{ .label = "-" },
        .{ .label = "退出", .id = "file.quit", .role = null },
    } },
    .{ .label = "编辑", .items = &.{
        // role 提供系统预定义行为（undo/redo/cut/copy/paste/delete/select_all）
        // 警告：有 role 的项必须同时给 id，否则菜单 id 表按叶子顺序映射会错位！
        .{ .label = "撤销", .id = "edit.undo", .role = "undo", .accel = "Ctrl+Z" },
        .{ .label = "复制", .id = "edit.copy", .role = "copy", .accel = "Ctrl+C" },
        .{ .label = "粘贴", .id = "edit.paste", .role = "paste", .accel = "Ctrl+V" },
    } },
},
```

`MenuItem` 字段表：

| 字段 | 類型 | 說明 |
|---|---|---|
| `label` | 字符串 | 顯示文字；`"-"` 表示分隔符 |
| `id` | `?[]const u8` | 葉子項唯一標識，點擊後通過 `menu` 事件的 `e.id` 傳回前端。**有 `role` 時必須同時設置 `id`** |
| `items` | `?[]MenuItem` | 非空則為子菜單 |
| `accel` | `?[]const u8` | 形如 `"Ctrl+N"`：既在菜單右側對齊顯示，**也會真正進入 ACCEL 加速鍵表響應鍵盤** |
| `role` | `?[]const u8` | 預定義編輯角色：`undo / redo / cut / copy / paste / delete / select_all` |
| `icon` | `?[]const u8` | 菜單項左側 `.ico` 路徑（16×16 渲染） |

### 執行時修改菜單與右鍵上下文菜單

```js
// 列出当前菜单树
const items = await window.zilt.menu.list();

// 给菜单新增/修改/移除条目（path 定位路径；add 的 opts 结构同菜单项）
await window.zilt.menu.add({ label: '新命令', id: 'cmd.new' });
await window.zilt.menu.set('新命令', { label: '改名后的命令' });
await window.zilt.menu.remove('新命令');

// 右键弹出上下文菜单：popup(x, y)（别名 show_menu(x, y)）
window.addEventListener('contextmenu', async (e) => {
  // 如果已经有 popup 上下文菜单挂好，可在空白处拦截浏览器默认菜单
  // e.preventDefault();
  // 在指定屏幕坐标弹出；弹出的叶子项点击同样触发 'menu' 事件
  // await window.zilt.menu.popup(e.screenX, e.screenY);
});
```

## 3. 全局快捷鍵（`hotkey`）：應用不在前臺也能響應

全局熱鍵有兩種註冊方式：

### 方式 A：編譯期靜態聲明（類型安全）

在 `Config` 中寫 `.hotkeys`，觸發後向前端發 `'hotkey'` 事件（`e.id` 對應聲明的 `id`）：

```zig
// key 编译期校验：只支持 "A"-"Z"、"0"-"9"、"F1"-"F12"
.hotkeys = &.{
    .{ .id = "quick-search", .key = "K", .ctrl = true, .shift = true },
    .{ .id = "boss-key", .key = "F9", .alt = true },
},
```

```js
window.zilt.on('hotkey', (e) => {
  if (e.id === 'quick-search') openSearchModal();
});
```

### 方式 B：執行期動態註冊（適合「設置頁讓用戶自定義快捷鍵」）

```js
try {
  await window.zilt.hotkey.register('my-paste', 'Ctrl+Alt+V'); // (id, accel)
  const all = await window.zilt.hotkey.list(); // [{ id, accel }]，可用于展示冲突报告
} catch (err) {
  console.error('快捷键被系统或其他软件占用：', err);
}

window.zilt.on('hotkey', (e) => {
  if (e.id === 'my-paste') doCustomPaste();
});

// 注销：window.zilt.hotkey.unregister('my-paste');
```

## 4. 深鏈接（`myapp://...`）與文件關聯（雙擊 `.xxx` 打開）

在 `Config` 中啟用（Windows 寫入 `HKCU` 註冊表，按用戶註冊，**不需要管理員權限**）：

```zig
.deep_link = .{
    .scheme = "myapp",      // 支持 myapp://open?id=123
    .register = true,       // 启动时注册协议处理器
    .file_ext = ".myapp",   // 可选：注册文件关联扩展名（双击 .myapp 文件唤起）
},
```

無論是通過協議 URL 打開還是雙擊關聯文件啟動，前端監聽 **`deepLink`** 事件即可拿到解析後的結構：

```js
window.zilt.on('deepLink', (p) => {
  // p 结构（与内置 TS 类型定义完全一致）：
  // {
  //   url?: string,          // myapp://open?id=123 形式的完整 URL
  //   files: string[],       // 通过文件关联打开的文件路径列表
  //   parsed?: {
  //     positional: string[], // 位置参数
  //     flags: { key: string; value: string | null }[],
  //     subcommand: string | null
  //   }
  // }
  console.log('收到深链接/文件唤起：', p.url, p.files);
  if (p.files?.length) openFilesInEditor(p.files);
});
```

> 啟動時攜帶的深鏈接參數會在**頁面導航完成後**派發（Windows 後端 `w.emitEventPayload("deepLink", ...)` 在導航完成回調裡發送），所以前端在頁面初始化階段註冊 `window.zilt.on('deepLink', ...)` 不會錯過冷啟動的那一次喚起。

## 5. 單實例保護（防止重複啟動多個 App）

```zig
.single_instance = true,
.single_instance_key = "<64 位十六进制密钥>", // 可选：32 字节密钥 hex
```

- 開啟後，用戶再次雙擊圖標啟動第二個實例時：**第二實例把命令行參數通過 IPC（Windows `WM_COPYDATA`）轉發給已執行的首實例**，然後第二實例以**退出碼 5 立即退出**。
- 首實例收到轉發來的參數後，同樣通過 **`deepLink` 事件**（含解析出的 `parsed` 參數結構）交給前端處理——比如「把新文件在已有窗口裡打開新標籤」。
- **安全進階**：設置 `single_instance_key`（64 個 hex 字符 = 32 字節密鑰）後，第二實例轉發的載荷會升級為密封形態（`{n,s,p}`，基於 HMAC-SHA256 認證保護）傳輸，**明文偽造的第二實例消息一律拒絕**。防止本地惡意進程偽造參數喚醒你的應用執行敏感操作。
