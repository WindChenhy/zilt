# 数据存储、文件、网络与系统 API 实战

这篇手册把日常做应用最常用的一批「内置后端能力」写清楚：不用自己写 Zig 绑定，直接在前端调 `window.zilt.*` 就能用（是否放行受 [ACL 权限](/guide/security-acl) 控制）。**所有调用底层都是 IPC，返回值基本都是 `Promise`，请记得 `await`。**

## 1. 键值存储：`store`（替代 localStorage 的原生持久化）

适合存用户设置、偏好、最后打开的文件路径等。数据保存在应用数据目录的 `store.json`（可用 `Config.store_encrypted` 控制加密）。

```js
await window.zilt.store.set('theme', 'dark');           // value 会被转成字符串！
await window.zilt.store.set('config', JSON.stringify({ fontSize: 14 })); // 对象务必自己 JSON.stringify

const theme = await window.zilt.store.get('theme');     // 返回字符串（不存在时按后端约定返回 null）
const cfg = JSON.parse((await window.zilt.store.get('config')) ?? '{}');
const keys = await window.zilt.store.keys();
const everything = await window.zilt.store.all();
await window.zilt.store.remove('theme');
```

::: warning 加密与跨平台差异
`Config.store_encrypted = true` 在 **Windows 上使用 DPAPI（当前用户作用域）加密存储值**（落盘带 `dpapi:` 标记）；**Linux 目前无 DPAPI，会明文落盘**（源码注释中已明确记录此边界，libsecret 未接入）。不要把高价值密钥无条件依赖 Linux 明文 store；密钥类数据建议在 Zig 后端用平台 keychain 或自行加密。
:::

## 2. 文件系统：`fs`（带目录作用域隔离）

`window.zilt.fs` 的所有方法都有可选的 `scope` 参数，用于限定文件根目录，防止页面乱写系统文件。**不传 `scope` 默认是 `'appData'`**（应用私有数据目录）。

| scope 名称 | 指向的目录 |
|---|---|
| `'appData'`（默认） | 应用数据根目录（如 Windows `%LOCALAPPDATA%\<app_id>`），所有平台最安全的首选 |
| `'appConfig'` / `'appCache'` | 应用配置目录 / 应用缓存目录 |
| `'documents'` / `'downloads'` / `'desktop'` | 用户文档 / 下载 / 桌面目录 |
| `'pictures'` / `'videos'` / `'home'` / `'temp'` | 图片 / 视频 / 用户主目录 / 临时目录 |
| `'exe'` | 应用可执行文件所在目录 |

非私有目录需要在 capability 的 `scopes` 里声明 `"fs:<scope>/**"`（或运行时 `window.zilt.acl.grant('fs', '<scope>/**')` 授权），否则会被拒绝（详见 [Security ACL](/guide/security-acl)）。

### 方法与返回值（已对照 `fs_shared.zig` 实测序列化）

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

::: tip 二进制与大文件怎么处理？
`fs.read` / `write` 是 UTF-8 文本语义（`write` 直接把字符串字节写入文件），**不要直接塞原始二进制乱码字符串**。处理大文件或二进制有两种稳妥姿势：
1. **分块读取**：`fs.readStream(path, { chunkSize: 65536, scope })` 流式读，块数据以 base64 经事件回调送达（`fs.watch` 同理发 `fsEvent`）。部分轻量后备后端未实装 `readStream`/`watch` 时返回对应 `NotAvailable` 错误，桌面主流后端（Windows 等）已实装。
2. **大文件原生复制/处理**：写入自己的 Zig `commands.zig` 命令，在 Zig 侧用 `std.Io` 原生流式拷贝，无 base64 膨胀，性能最好。
:::

## 3. 数据库：`sql`（内置 SQLite，可切 MySQL / PostgreSQL）

不需要额外编译第三方绑定，直接用 `window.zilt.sql`：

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

切远端数据库引擎：第 4 个可选参数 `engine` 传 `'mysql'`、`'postgresql'`（或 `'postgres'`），此时第 1 参数 `db` 填连接串 DSN（例如 `'mysql://user:pass@host:3306/db'`）。非 sqlite 引擎的迁移版本通过 `zilt_schema_migrations` 表记录。

## 4. 网络请求：`http`（走原生栈，不受浏览器 CORS 限制）

由 Zig 后端发起 HTTP，绕开页面 CORS，且能配代理与超时：

### 普通请求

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

远端 URL 需匹配 `scopes` 中的 `http:` 规则（如 `"http:https://api.example.com/*"`）。

### 流式下载（带进度回调）

```js
const { status, bytes, chunks } = await window.zilt.http.stream(
  { url: 'https://example.com/big-file.bin', timeout_ms: 120000 },
  (chunkBytes, seq) => {
    // chunkBytes 是 Uint8Array；可在此累加字节数计算下载百分比
  }
);
// 完成后拿到完整 Uint8Array（bytes）与块数（chunks）
```

### Multipart 上传与断点续传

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

::: info 上传进度的平台差异（源码注释实锤）
Windows 上 `onProgress` 是约 **10Hz 节流的真实字节进度**；Linux（libsoup3）因没有字节级上传进度 API，只能给 **0 / total 两帧粗粒度进度**。UI 进度条要做「不确定进度」兜底动画。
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

`ws` 的 Promise `connect` 负责发起连接并返回连接 `id`；后续握手与消息结果都通过 `ws.on(id, cb)` 回调流式送达。`wss://` 走系统原生 TLS/代理栈。

## 6. 原生对话框：`window.zilt.dialog`

无需写 Zig 命令，前端直接弹系统原生对话框（模态，语义对齐 Tauri dialog）：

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

在 Zig 后端 `Context` 上还有更全的同步对话框（`pickColor` 取颜色返回颜色整数、`pickFont` 选字体），适合在后端命令里调用（见 [命令与 IPC](/guide/commands-ipc)）。

## 7. 子进程、系统信息与桌面集成

### 子进程 `process`（执行外部命令/CLI 工具）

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

执行外部程序需在 `scopes` 配 `"shell:<程序名>"`（如 `"shell:git"`）或经 ACL 放行。打包外部二进制 sidecar 的约定见 [快速开始](/guide/getting-started) 的 `external_bin`。

### 系统信息、开机自启、外观、任务栏、通知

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

## 8. 移动端专属能力（桌面端返回 `MobileNotAvailable`）

`window.zilt.mobile.*`（分享、震动、定位、生物识别、原生文件选择、扫码、NFC、推送、原生弹窗）以及 `window.zilt.nativePlugins` 面向 iOS/Android，调用方式与示例见 [移动端、MCP 与调试](/guide/mobile-mcp-agent)。
