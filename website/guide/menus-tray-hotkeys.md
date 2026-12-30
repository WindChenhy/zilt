# 托盘、菜单、快捷键、深链接与单实例

桌面应用区别于网页的核心体验——**驻留托盘、原生菜单栏、全局热键唤起、URL Scheme / 双击文件唤起**——Zilt 都提供了声明式配置和运行时 API 两套入口。

## 1. 系统托盘与「托盘附着弹窗」（类微信/小工具形态）

很多工具类应用想要的效果是：**点托盘图标弹出一个小面板，鼠标移开自动隐藏；右键托盘图标弹出设置菜单；点窗口关闭按钮不退出而是缩回托盘。**

### 方式 A：菜单式托盘（最通用）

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

前端监听菜单点击（**托盘菜单和顶部菜单栏的叶子项点击都触发 `'menu'` 事件**，靠 `id` 区分）：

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

运行期动态改托盘图标与提示：

```js
await window.zilt.tray.setTooltip('新状态：空闲');
await window.zilt.tray.setIcon('/tray-busy.ico');
await window.zilt.tray.setDarkIcon('/tray-dark.ico'); // 暗色主题专用托盘图标（null 恢复亮色）
```

### 方式 B：附着窗口托盘（`attach_window`，左键弹面板、右键菜单）

设置 `tray.attach_window` 为某个窗口的 `label` 后，左键点击托盘图标会 toggle 该窗口显示/隐藏，右键仍弹 `tray.menu`：

```zig
// src/main.zig：配合窗口配置一起写
// 注意：附着小窗一般是独立创建的隐藏窗口（带 hideOnFocusLost），
// 或者在 window.create 里把窗口 label 设为一致。
```

前端侧把对应小窗提前建好并隐藏（或者用小窗专属 `hideOnFocusLost` 参数实现点别处自动收起）：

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

::: info 平台实现细节
macOS 在 attach 模式下不把菜单直接挂在 `NSStatusItem.menu`（否则左键会被原生菜单吞掉），而是 button 监听 `trayAttachAction:` 做左键 toggle、右键 `popUpStatusItemMenu:` 弹菜单，插件往托盘菜单注入的项保存在框架自持的 `tray_menu` 中。Windows 端同理支持左键显示/隐藏窗口、右键托盘菜单。
:::

## 2. 原生菜单栏与动态菜单（`menu`）

### 静态菜单栏与 `MenuItem` 字段

在 `Config.menu` 传入树形数组。菜单栏的顶级项是带子菜单 `items` 的 `MenuItem`，叶子项需有 `id` 用于事件分发：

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

| 字段 | 类型 | 说明 |
|---|---|---|
| `label` | 字符串 | 显示文字；`"-"` 表示分隔符 |
| `id` | `?[]const u8` | 叶子项唯一标识，点击后通过 `menu` 事件的 `e.id` 传回前端。**有 `role` 时必须同时设置 `id`** |
| `items` | `?[]MenuItem` | 非空则为子菜单 |
| `accel` | `?[]const u8` | 形如 `"Ctrl+N"`：既在菜单右侧对齐显示，**也会真正进入 ACCEL 加速键表响应键盘** |
| `role` | `?[]const u8` | 预定义编辑角色：`undo / redo / cut / copy / paste / delete / select_all` |
| `icon` | `?[]const u8` | 菜单项左侧 `.ico` 路径（16×16 渲染） |

### 运行时修改菜单与右键上下文菜单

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

## 3. 全局快捷键（`hotkey`）：应用不在前台也能响应

全局热键有两种注册方式：

### 方式 A：编译期静态声明（类型安全）

在 `Config` 中写 `.hotkeys`，触发后向前端发 `'hotkey'` 事件（`e.id` 对应声明的 `id`）：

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

### 方式 B：运行期动态注册（适合「设置页让用户自定义快捷键」）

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

## 4. 深链接（`myapp://...`）与文件关联（双击 `.xxx` 打开）

在 `Config` 中启用（Windows 写入 `HKCU` 注册表，按用户注册，**不需要管理员权限**）：

```zig
.deep_link = .{
    .scheme = "myapp",      // 支持 myapp://open?id=123
    .register = true,       // 启动时注册协议处理器
    .file_ext = ".myapp",   // 可选：注册文件关联扩展名（双击 .myapp 文件唤起）
},
```

无论是通过协议 URL 打开还是双击关联文件启动，前端监听 **`deepLink`** 事件即可拿到解析后的结构：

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

> 启动时携带的深链接参数会在**页面导航完成后**派发（Windows 后端 `w.emitEventPayload("deepLink", ...)` 在导航完成回调里发送），所以前端在页面初始化阶段注册 `window.zilt.on('deepLink', ...)` 不会错过冷启动的那一次唤起。

## 5. 单实例保护（防止重复启动多个 App）

```zig
.single_instance = true,
.single_instance_key = "<64 位十六进制密钥>", // 可选：32 字节密钥 hex
```

- 开启后，用户再次双击图标启动第二个实例时：**第二实例把命令行参数通过 IPC（Windows `WM_COPYDATA`）转发给已运行的首实例**，然后第二实例以**退出码 5 立即退出**。
- 首实例收到转发来的参数后，同样通过 **`deepLink` 事件**（含解析出的 `parsed` 参数结构）交给前端处理——比如「把新文件在已有窗口里打开新标签」。
- **安全进阶**：设置 `single_instance_key`（64 个 hex 字符 = 32 字节密钥）后，第二实例转发的载荷会升级为密封形态（`{n,s,p}`，基于 HMAC-SHA256 认证保护）传输，**明文伪造的第二实例消息一律拒绝**。防止本地恶意进程伪造参数唤醒你的应用执行敏感操作。
