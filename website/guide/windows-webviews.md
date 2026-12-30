# 多窗口、子 WebView 与窗口外观实战

Zilt 的窗口系统既能写经典原生壳，也能做**无边框自绘标题栏、覆盖式标题栏、托盘弹出小窗、内嵌多 WebView 面板**（类似 VS Code 分栏预览或 Electron BrowserView）。

## 1. 主窗口初始参数：`Config` 里的窗口字段

在 `src/main.zig` 的 `zilt.Config` 里可以直接配置主窗口的初始状态：

| 字段 | 类型 / 默认 | 说明 |
|---|---|---|
| `title` / `width` / `height` | `"Zilt App"` / `900` / `640` | 初始标题与尺寸 |
| `x` / `y` | `null`（系统默认位置） | 初始屏幕坐标 |
| `resizable` / `decorations` | `true` / `true` | 是否可缩放、是否保留原生边框与标题栏 |
| `titlebar_overlay` | `false` | **覆盖式标题栏**：客户区铺满整个窗口（无原生标题栏），需配合 `data-zilt-drag-region` 拖动，四边仍可缩放 |
| `transparent` | `false` | WebView 背景透明（配合前端透明 CSS 可透出桌面；圆角窗口常和 mask 搭配） |
| `vibrancy` | `null`（仅 macOS） | 毛玻璃材质：`.sidebar`、`.hud`、`.window`（对应 `NSVisualEffectView`） |
| `background_color` | `null`（白色） | WebView 默认背景色（`0xRRGGBB`），深色应用可设深色避免启动白屏闪烁 |
| `always_on_top` / `skip_taskbar` | `false` / `false` | 置顶、从任务栏/Alt-Tab 隐藏 |
| `min_width` / `min_height` / `max_width` / `max_height` | `null` | 外层窗口尺寸上下限（像素） |
| `close_requested_event` | `false` | 点击关闭时先发 `windowCloseRequested` 事件，需前端确认后再调关闭 |
| `state_key` / `persist_window_state` | `null` / `false` | 持久化窗口位置尺寸/最大化/全屏（按 `label` 保存到数据目录） |
| `icon` | `null`（内置图标） | 窗口与托盘默认图标资产路径（如 `"/app.ico"`） |

## 2. 运行时创建子窗口：`window.zilt.window.create`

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

### 参数命名规则（非常重要）

- `create` 只对下列字段做了 **camelCase → snake_case** 自动映射：`userAgent`、`stateKey`、`closeRequested`、`titlebarOverlay`、`backgroundColor`、`hideOnFocusLost`、`hideOnEscape`、`preventOverflow`、`titlebarDoubleClick`、`moveDebounceMs`、`keyBindings`、`dragDrop`、`dragSource`。
- **其余字段请直接传 snake_case**（与 `WindowOptions` 字段名一致），例如 `always_on_top`、`min_width`、`max_height`、`skip_taskbar`、`partition`。不要凭猜测全写 camelCase。
- 从后端 Zig 里创建新窗口用 `ctx.newWindow(opts)`，`opts` 类型为 `zilt.ipc.WindowOptions`（字段全为 snake_case，如 `.always_on_top = true`），返回新窗口 `u32` id。

## 3. 窗口控制 API 速查（`window.zilt.window.*`）

除了 `create` 第一个参数是配置对象外，其余窗口方法基本都是 **`(…参数, id?)`**：**最后一个可选参数 `id` 省略时操作当前窗口**（后端默认回落到 `current_window`）。

| 分类 | 方法（`id` 省略 = 当前窗口） |
|---|---|
| 查询 | `list()`、`state(id)` |
| 显示与焦点 | `show(id)`、`hide(id)`、`focus(id)`、`close(id)`、`destroy(id)`（直接销毁，不等前端确认）、`app.quit()` 退出整个应用 |
| 尺寸与位置 | `setSize(w, h, id)`、`setPosition(x, y, id)`、`center(id)`、`setMinMax({ minWidth, minHeight, maxWidth, maxHeight }, id)` |
| 最大化与全屏 | `maximize(id)`、`minimize(id)`、`restore(id)`、`toggleMaximize(id)`、`fullscreen(enabled, id)`、`fullscreenOnMonitor(index, id)`、`setSimpleFullscreen(enabled, id)` |
| 屏幕与外观 | `setScreen(index, id)`、`setTitle(text, id)`、`setIcon(path, id)`、`setTheme({ dark, captionColor, textColor, borderColor }, id)`、`setBackgroundColor`（用 `backgroundColor` 创建参数） |
| 边框与行为 | `setDecorations(on, id)`、`setResizable(on, id)`、`setButtonState({ closable, minimizable, maximizable }, id)`、`startDragging(id)`、`startResizeDragging(edge, id)` |
| 置顶与任务栏 | `alwaysOnTop(on, id)`、`setAlwaysOnBottom(on, id)`、`skipTaskbar(on, id)`、`setAllWorkspaces(on, id)`（Linux 工作区钉住） |
| 进阶精细控制 | `setShadow(on, id)`、`setFocusable(on, id)`、`setEnabled(on, id)`、`setContentProtected(on, id)`（防截屏/录屏保护，平台支持范围内生效）、`setIgnoreCursorEvents(ignore, id)`（点击穿透）、`setCursor(kind, id)`、`setCursorVisible(v, id)`、`reparent(newParentId, id)` |

### 无边框自绘标题栏完整配方

**步骤 1**：在 `src/main.zig` 的 `Config` 里设置（或在 `window.create` 里对子窗口传 `titlebarOverlay: true`）：

```zig
.decorations = false,          // 或 .titlebar_overlay = true（覆盖式，四边保留原生缩放）
.min_width = 640,
.min_height = 480,
.background_color = 0x16191f,  // 与深色背景一致，避免闪烁
```

**步骤 2**：前端 HTML/CSS 写标题栏——**拖动区域加 `data-zilt-drag-region` 属性**，按钮加 `data-zilt-window`（或 JS 调用）：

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

> 也可以不自己写 JS 点击处理：开启 `window.zilt.wml.enable()`（或 `<html data-zilt-wml>`）后，直接把按钮写成 `<button data-zilt-window="minimize">—</button>` 即可，见 [命令与 IPC 的 WML 一节](/guide/commands-ipc)。

## 4. 关闭前确认（拦截关闭按钮）

想让用户点了关闭按钮后先弹「有未保存更改，确定退出吗？」：

1. `Config.close_requested_event = true`（或 `window.create({ closeRequested: true })`）。
2. 前端监听关闭请求事件，确认后再调关闭方法：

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

## 5. 单窗口多子 WebView（`webviews.*`）：嵌入独立页面/分栏

`window.zilt.webviews` 在当前窗口内创建**独立于主页面之外的子 WebView**（不是 iframe！有自己的渲染进程/控制器与独立隔离能力）：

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

### 使用子 WebView 必须知道的 4 条边界

1. **异步就绪与排队**：`create` 立即返回 `{ id }`，底层 WebView controller 异步就绪；在就绪前调用的 `navigate` 会被框架排队处理。
2. **事件广播范围**：子 webview 内可以 `invoke` 调用后端命令，但**后端 `ctx.emit` 等事件广播主要发往主页面**（若需要给子视图推数据，可用 `webviews.eval` 派发前端自定义 DOM 事件，或让子页面主动轮询/invoke）。macOS 上子视图 eval 结果通过框架内部事件回传，`webviews.eval` 已封装成 Promise。
3. **坐标与生命周期**：子 WebView 是盖在 HTML 上面的原生视图——**它会遮挡主页面 DOM**（不能靠在它上面叠放普通 HTML 按钮而不被挡住，除非留出区域或 `reparent`/隐藏），窗口缩放或移动面板时记得同步 `setBounds`。切换主窗口路由离开时记得 `remove` 清理。
4. **CDP 平台差异**：`webviews.cdp(id, method, params)` 走独立 CDP 会话（事件 `webviewsCdp`），**CDP 完整支持仅 Windows 提供**，macOS / Linux 子 webview 的 CDP 调用返回 `NotSupported`。`webviews.setBrowserAccelerators(id, on)` 控制子 webview 是否响应浏览器加速键。

## 6. 当前主 WebView 的运行时控制（`window.zilt.webview.*`）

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

### 窗口 `window.open` / 新窗口请求策略：`onNewWindow`

页面里的 `target="_blank"` 或 `window.open` 默认行为不安全，Zilt 提供可编程策略钩子（配合 `Config.webview` 的新窗口模式使用）：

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

### CDP 专属功能（仅 Windows）

`window.zilt.webview.cdp(method, params)` 是 WebView2 的完整 Chrome DevTools Protocol 逃生舱，基于它的两个便捷封装——`captureScreenshot(opts)`（返回 `data:image/png;base64,...` 可直接塞进 `<img src>`）和 `setExtraHeaders(headers)`——同样**依赖 CDP，因此仅在 Windows 可用**；跨平台截图请用 CLI 的 `zilt shot`（平台覆盖见 [平台能力矩阵](/guide/platform-matrix)）。另外 `printToPdf(path)` 目前 Windows 实装、Linux 返回不支持错误。
