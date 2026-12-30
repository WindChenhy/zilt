# 數據存儲、文件、網路與系統 API 實戰

這篇手冊把日常做應用最常用的一批「內置後端能力」寫清楚：不用自己寫 Zig 綁定，直接在前端調 `window.zilt.*` 就能用（是否放行受 [ACL 權限](/zh-tw/guide/security-acl) 控制）。**所有調用底層都是 IPC，返回值基本都是 `Promise`，請記得 `await`。**

## 1. 鍵值存儲：`store`（替代 localStorage 的原生持久化）

適合存用戶設置、偏好、最後打開的文件路徑等。數據保存在應用數據目錄的 `store.json`（可用 `Config.store_encrypted` 控制加密）。

```js
await window.zilt.store.set('theme', 'dark');           // value 会被转成字符串！
await window.zilt.store.set('config', JSON.stringify({ fontSize: 14 })); // 对象务必自己 JSON.stringify

const theme = await window.zilt.store.get('theme');     // 返回字符串（不存在时按后端约定返回 null）
const cfg = JSON.parse((await window.zilt.store.get('config')) ?? '{}');
const keys = await window.zilt.store.keys();
const everything = await window.zilt.store.all();
await window.zilt.store.remove('theme');
```

::: warning 加密與跨平臺差異
`Config.store_encrypted = true` 在 **Windows 上使用 DPAPI（當前用戶作用域）加密存儲值**（落盤帶 `dpapi:` 標記）；**Linux 目前無 DPAPI，會明文落盤**（源碼註釋中已明確記錄此邊界，libsecret 未接入）。不要把高價值密鑰無條件依賴 Linux 明文 store；密鑰類數據建議在 Zig 後端用平臺 keychain 或自行加密。
:::

## 2. 文件系統：`fs`（帶目錄作用域隔離）

`window.zilt.fs` 的所有方法都有可選的 `scope` 參數，用於限定文件根目錄，防止頁面亂寫系統文件。**不傳 `scope` 預設是 `'appData'`**（應用私有數據目錄）。

| scope 名稱 | 指向的目錄 |
|---|---|
| `'appData'`（預設） | 應用數據根目錄（如 Windows `%LOCALAPPDATA%\<app_id>`），所有平臺最安全的首選 |
| `'appConfig'` / `'appCache'` | 應用配置目錄 / 應用緩存目錄 |
| `'documents'` / `'downloads'` / `'desktop'` | 用戶文檔 / 下載 / 桌面目錄 |
| `'pictures'` / `'videos'` / `'home'` / `'temp'` | 圖片 / 影片 / 用戶主目錄 / 臨時目錄 |
| `'exe'` | 應用可執行文件所在目錄 |

非私有目錄需要在 capability 的 `scopes` 裡聲明 `"fs:<scope>/**"`（或執行時 `window.zilt.acl.grant('fs', '<scope>/**')` 授權），否則會被拒絕（詳見 [Security ACL](/zh-tw/guide/security-acl)）。

### 方法與返回值（已對照 `fs_shared.zig` 實測序列化）

```js
// 写文本：直接写字符串字节，成功返回 true（默认单次写上限 32 MiB）
await window.zilt.fs.write('notes/a.txt', '你好 Zilt');           // scope 省略 = appData

// 读文本：直接返回字符串内容！（上限默认 32 MiB，超限抛 FileTooLarge）
const text = await window.zilt.fs.read('notes/a.txt');

await window.zilt.fs.append('notes/a.txt', '\n追加一行');
const ok = await window.zilt.fs.exists('notes/a.txt');           // 返回 true / false
const entries = await window.zilt.fs.readDir('notes');            // [{ name, dir, size }] 数组！
const info = await window.zilt.fs.stat('notes/a.txt');
await window.zilt.fs.mkdir('backup');
await window.zilt.fs.rename('notes/a.txt', 'notes/b.txt');
await window.zilt.fs.copy('notes/b.txt', 'backup/b-copy.txt');   // 源与目标各自过 ACL 校验
await window.zilt.fs.remove('notes/b.txt');                      // 删除文件，返回布尔值
await window.zilt.fs.removeDir('backup');

// 查询各 scope 在磁盘上的真实根路径：返回 { appData: "...", documents: "...", ... }
const roots = await window.zilt.fs.roots();
console.log('应用数据目录：', roots.appData);

// 读写用户 Documents 下的文件（需配 scope）
await window.zilt.fs.write('todo.md', '# 清单', 'documents');
const content = await window.zilt.fs.read('todo.md', 'documents');
```

::: tip 二進制與大文件怎麼處理？
`fs.read` / `write` 是 UTF-8 文本語義（`write` 直接把字符串字節寫入文件），**不要直接塞原始二進制亂碼字符串**。處理大文件或二進制有兩種穩妥姿勢：
1. **分塊讀取**：`fs.readStream(path, { chunkSize: 65536, scope })` 流式讀，塊數據以 base64 經事件回調送達（`fs.watch` 同理發 `fsEvent`）。部分輕量後備後端未實裝 `readStream`/`watch` 時返回對應 `NotAvailable` 錯誤，桌面主流後端（Windows 等）已實裝。
2. **大文件原生複製/處理**：寫入自己的 Zig `commands.zig` 命令，在 Zig 側用 `std.Io` 原生流式拷貝，無 base64 膨脹，性能最好。
:::

## 3. 數據庫：`sql`（內置 SQLite，可切 MySQL / PostgreSQL）

不需要額外編譯第三方綁定，直接用 `window.zilt.sql`：

```js
// 第 1 参 db：SQLite 为数据库文件路径；MySQL/PostgreSQL 为连接 DSN
const db = 'app.db';

// 事务化迁移：sqlite 成功后将 PRAGMA user_version 设为 version；支持语句数组
await window.zilt.sql.migrate(db, 1, [
  `CREATE TABLE IF NOT EXISTS notes (
     id INTEGER PRIMARY KEY AUTOINCREMENT,
     title TEXT NOT NULL,
     body TEXT NOT NULL
   )`,
]);

// 执行写操作（params 直接传 JS 原生值）
const r = await window.zilt.sql.execute(
  db,
  'INSERT INTO notes (title, body) VALUES (?, ?)',
  ['第一条笔记', '支持参数化查询防注入']
);

// 查询：返回行结果数组
const rows = await window.zilt.sql.query(
  db,
  'SELECT id, title FROM notes WHERE title LIKE ? ORDER BY id DESC LIMIT ?',
  ['%笔记%', 20]
);
console.log(rows);

// 参数类型映射规则：number → int/real，string → text，null → 空值；
// 也可显式写对象标记 { int: 1 } / { real: 1.5 } / { text: 'x' }。
```

切遠端數據庫引擎：第 4 個可選參數 `engine` 傳 `'mysql'`、`'postgresql'`（或 `'postgres'`），此時第 1 參數 `db` 填連接串 DSN（例如 `'mysql://user:pass@host:3306/db'`）。非 sqlite 引擎的遷移版本通過 `zilt_schema_migrations` 表記錄。

## 4. 網路請求：`http`（走原生棧，不受瀏覽器 CORS 限制）

由 Zig 後端發起 HTTP，繞開頁面 CORS，且能配代理與超時：

### 普通請求

```js
const res = await window.zilt.http.request({
  url: 'https://api.example.com/items',
  method: 'POST',                 // 默认 'GET'
  headers: { 'Content-Type': 'application/json', Authorization: 'Bearer xxx' }, // 也可直接传 'K: V\n' 字符串
  body: JSON.stringify({ name: 'demo' }),
  timeout_ms: 15000,              // 默认 30000ms
  followRedirects: true,          // 默认 true
  // proxy: 'http://127.0.0.1:7890', // 可选代理
  // insecureTls: false,          // 忽略证书错误仅限自签测试，生产严禁开启！
});
if (res.status >= 200 && res.status < 300) {
  const data = JSON.parse(res.body);
}
```

遠端 URL 需匹配 `scopes` 中的 `http:` 規則（如 `"http:https://api.example.com/*"`）。

### 流式下載（帶進度回調）

```js
const { status, bytes, chunks } = await window.zilt.http.stream(
  { url: 'https://example.com/big-file.bin', timeout_ms: 120000 },
  (chunkBytes, seq) => {
    // chunkBytes 是 Uint8Array；可在此累加字节数计算下载百分比
  }
);
// 完成后拿到完整 Uint8Array（bytes）与块数（chunks）
```

### Multipart 上傳與斷點續傳

```js
// 1) multipart/form-data 上传（内部强制 POST）
await window.zilt.http.upload({
  url: 'https://api.example.com/upload',
  parts: [
    { name: 'field1', data: 'hello' }, // 文本字段 encoding 默认 'text'
    // 二进制文件字段：传 base64 字符串并显式写 encoding: 'base64'
    // { name: 'file', filename: 'a.png', contentType: 'image/png', encoding: 'base64', data: base64Str },
  ],
  onProgress: (written, total) => {
    console.log(`上传 ${written}/${total}`);
  },
});

// 2) 断点续传分块上传（TUS-lite：PATCH + Upload-Offset，状态落盘 appData，重启后接着传）
try {
  await window.zilt.http.uploadResumable({
    url: 'https://upload.example.com/tus/123',
    path: 'C:/Users/me/Videos/big.mp4', // 本地文件绝对路径（受 fs scope 校验）
    chunkSize: 64 * 1024,               // 默认 65536 字节
    onProgress: (written, total) => console.log(written, total),
  });
} catch (e) {
  // 中断时错误对象会带上已持久化的 offset，下次重调自动从断点继续
  console.error('上传中断，已传 offset =', e.offset);
}
```

::: info 上傳進度的平臺差異（源碼註釋實錘）
Windows 上 `onProgress` 是約 **10Hz 節流的真實字節進度**；Linux（libsoup3）因沒有字節級上傳進度 API，只能給 **0 / total 兩幀粗粒度進度**。UI 進度條要做「不確定進度」兜底動畫。
:::

## 5. WebSocket：`ws`

```js
const id = await window.zilt.ws.connect('wss://echo.websocket.org', {
  // headers: { Authorization: 'Bearer token' },
});

const off = window.zilt.ws.on(id, (evt) => {
  // 事件来自 wsEvent，按 evt.kind 区分：'open' | 'message' | 'close' | 'error'
  if (evt.kind === 'message') console.log('收到 WS 消息：', evt);
  if (evt.kind === 'close') off();
});

await window.zilt.ws.send(id, 'hello websocket');
await window.zilt.ws.close(id, 1000, 'bye');
```

`ws` 的 Promise `connect` 負責發起連接並返回連接 `id`；後續握手與消息結果都通過 `ws.on(id, cb)` 回調流式送達。`wss://` 走系統原生 TLS/代理棧。

## 6. 原生對話框：`window.zilt.dialog`

無需寫 Zig 命令，前端直接彈系統原生對話框（模態，語義對齊 Tauri dialog）：

```js
// 打开单个文件：用户取消返回 null，确认返回路径字符串
const path = await window.zilt.dialog.openFile({
  title: '选择图片',
  filters: [{ name: '图片', pattern: '*.png;*.jpg' }], // 注意字段是 name + pattern
});

// 打开多个文件：返回路径数组（取消按后端返回空/空值，先判空）
const files = await window.zilt.dialog.pickFiles({ title: '选择多个文件' });

// 另存为：default_name 用下划线命名（参数直接透传给 Zig，不做 camelCase 转换！）
const saveTo = await window.zilt.dialog.saveFile({ title: '导出', default_name: 'export.json' });

// 选目录
const dir = await window.zilt.dialog.pickFolder({ title: '选择项目目录' });

// 消息框：返回 'ok' | 'cancel' | 'yes' | 'no'
const answer = await window.zilt.dialog.messageBox({
  caption: '删除确认',
  text: '删除后无法恢复，继续吗？',
  kind: 'warning',        // 'info' | 'warning' | 'error' | 'question'
  buttons: 'yes_no',      // 'ok' | 'ok_cancel' | 'yes_no'
});
if (answer === 'yes') { /* 执行删除 */ }
```

在 Zig 後端 `Context` 上還有更全的同步對話框（`pickColor` 取顏色返回顏色整數、`pickFont` 選字體），適合在後端命令裡調用（見 [命令與 IPC](/zh-tw/guide/commands-ipc)）。

## 7. 子進程、系統信息與桌面集成

### 子進程 `process`（執行外部命令/CLI 工具）

```js
// spawn({ id, argv, path })：id 建议自己指定唯一正整数（不传默认 0，多个进程会串号！）
// 参数是 argv 数组（argv[0] 为可执行程序）；当前工作目录字段名在底层 builtin 中是 `path`
const p = await window.zilt.process.spawn({
  id: 1001,
  argv: ['git', 'status', '--short'],
  path: 'C:/work/my-repo', // 可选：工作目录
});

const offProc = window.zilt.process.on(1001, (evt) => {
  // stdout / stderr / 退出事件都通过 processEvent 发给匹配的 id；先用 console.log(evt) 看字段结构
  console.log('子进程事件：', evt);
});

const running = await window.zilt.process.list();
await window.zilt.process.kill(1001, 1); // 终止指定 id 进程
```

執行外部程序需在 `scopes` 配 `"shell:<程序名>"`（如 `"shell:git"`）或經 ACL 放行。打包外部二進制 sidecar 的約定見 [快速開始](/zh-tw/guide/getting-started) 的 `external_bin`。

### 系統信息、開機自啟、外觀、任務欄、通知

```js
// 系统信息
const all = await window.zilt.system.info('all'); // 也可 'os' / 'monitors' 或直接用 os() / monitors()
const osInfo = await window.zilt.system.os();
const monitors = await window.zilt.system.monitors();
const cursor = await window.zilt.system.cursorPosition(); // 全局屏幕坐标光标位置
// 需要管理员权限重启当前应用：window.zilt.system.adminRestart(['--flag'])

// 开机自启（query 返回 { enabled, command }）
const st = await window.zilt.autostart.query();
await window.zilt.autostart.enable(['--minimized']); // 可附带启动参数
await window.zilt.autostart.disable();
await window.zilt.autostart.toggle();

// 窗口外观应用（如暗色材质、圆角 cornerPreference）
await window.zilt.appearance.apply({ cornerPreference: 'round' });

// 任务栏进度与徽标
await window.zilt.taskbar.progress(45, 'normal'); // kind: 'normal' | 其他状态字符串
await window.zilt.taskbar.clearProgress();
await window.zilt.taskbar.badgeCount(3);          // 数字徽标，0 清除（Windows 绘文本 / Linux Unity LauncherEntry）
await window.zilt.taskbar.flash(3);               // 任务栏图标闪烁提醒

// 系统通知（进度通知可 update 更新进度条）
await window.zilt.notification.show({ title: '构建完成', body: '耗时 12 秒' });
const permStatus = await window.zilt.notification.status();

// 计划通知：基于应用进程内 timer，到点发通知（应用在退出状态不会被系统闹钟唤醒）
await window.zilt.notification.schedule({ tag: 'remind-1', title: '提醒', body: '休息一下', delay_ms: 60000 });

// 用系统默认浏览器/程序打开 URL 或路径（也可用 window.zilt.opener.*）
await window.zilt.shell.openUrl('https://github.com/WindChenhy/zilt');
await window.zilt.opener.reveal('C:/Users/me/Desktop/report.pdf');

// 路径工具：都是异步 Promise！
const joined = await window.zilt.path.join('a', 'b', 'c.txt');
const base = await window.zilt.path.basename(joined);
const dir = await window.zilt.path.dirname(joined);
const ext = await window.zilt.path.extname('a.txt');
const norm = await window.zilt.path.normalize(joined);
```

## 8. 移動端專屬能力（桌面端返回 `MobileNotAvailable`）

`window.zilt.mobile.*`（分享、震動、定位、生物識別、原生文件選擇、掃碼、NFC、推送、原生彈窗）以及 `window.zilt.nativePlugins` 面向 iOS/Android，調用方式與示例見 [移動端、MCP 與偵錯](/zh-tw/guide/mobile-mcp-agent)。
