# 实战教程：第一个完整应用

这一篇带你在 **一个教程内** 从零做出一个能日常使用的桌面应用：**Zilt Todo（待办清单）**。你会依次完成：

创建工程并跑起来 → 写一个 Zig 后端命令 → 写前端界面与数据持久化 → 接入系统托盘和全局快捷键 → 收紧权限 ACL → 改应用名、图标和版本 → 打包出安装包。

每一步都给出**完整可复制的代码**，照着做即可；想深入了解某个概念时，跟着链接去对应指南。本教程所有 API 均对照 Zilt 1.0.1 源码与模板。

::: tip 前置条件
已完成 [快速开始 §1](/guide/getting-started)：装好 **Zig 0.17.1** 与平台依赖，并在框架仓库里执行过一次 `zig build`（生成 `zig-out/bin/zilt` CLI）。
:::

## 第 1 步：创建项目并跑起来

在**框架仓库根目录**执行（`zilt new` 会从当前仓库读取框架源码与模板）：

```sh
# macOS / Linux
./zig-out/bin/zilt new ../zilt-todo -t vanilla -n zilt-todo

# Windows PowerShell / CMD
.\zig-out\bin\zilt.exe new ..\zilt-todo -t vanilla -n zilt-todo

cd ../zilt-todo      # Windows: cd ..\zilt-todo
zig build run
```

你应该看到标题为 **Zilt Todo** 的窗口弹出，页面上有模板自带的 `greet → Zig`、`系统通知`、`打开文件…` 按钮——这就说明前端页面、Zig 后端和 IPC 已经全部打通。

- 这里选 `vanilla` 模板：**零构建步骤**，`frontend/` 目录就是最终资产目录，改完直接 `zig build run` 即可，适合先专注理解核心机制。
- 想用 Vue / React / Svelte 等框架：把 `-t` 换成对应模板名（如 `-t react-ts`），生成后先 `cd frontend && npm install`，再用 `zig build frontend` 构建前端，最后 `zig build run`；其余步骤概念完全一致。
- 生成项目的完整文件地图见 [学习路径与核心概念](/guide/learning-path)。

## 第 2 步：写第一个后端命令

模板的 `src/commands.zig` 已经自带 `greet`、`notifyMe`、`pickFile`、`exitApp` 等示例命令。现在新增一个真正用于待办清单的命令 `todoSummary`，由 Zig 计算并返回统计文案。

打开 `src/commands.zig`，在文件末尾追加：

```zig
/// 根据前端传来的总数与已完成数，返回一句统计文案。
/// 参数键名（total / done）就是前端 invoke 时 JSON 的键名，保持 snake_case。
pub fn todoSummary(ctx: Context, args: struct { total: u32, done: u32 }) !struct { text: []const u8 } {
    const pending = args.total -| args.done; // 饱和减法：done > total 时也不会下溢
    const text = try std.fmt.allocPrint(
        ctx.allocator,
        "共 {d} 项 · 待办 {d} 项 · 已完成 {d} 项",
        .{ args.total, pending, args.done },
    );
    return .{ .text = text };
}
```

要点回顾（详见 [命令与前后端 IPC](/guide/commands-ipc)）：

- `src/commands.zig` 里每个 `pub fn (ctx, args) !Return` 都会自动成为前端可 `invoke` 的命令，函数名就是命令名；
- 动态字符串必须用 `ctx.allocator` 分配（`std.fmt.allocPrint`），不能返回栈上的临时缓冲；
- 返回 `!T` 时抛出的错误会让前端 Promise reject；正常业务失败更推荐返回 `{ ok, reason }` 结构。

改完可以顺手跑一下 `zig build test`（模板会跑框架与工具单测）；如果项目是 TypeScript 模板，执行 `zig build gen` 后还能在 `frontend/bindings/zilt.ts` 里拿到带类型的 `todoSummary(total, done)` 包装函数。

## 第 3 步：写前端界面与数据持久化

用下面三份文件替换 `frontend/` 下的模板文件。界面逻辑很简单：输入框添加待办、复选框切换完成、删除按钮移除、底部显示统计；数据用 `window.zilt.store` 持久化到应用数据目录（重启应用后仍在）。

### 3.1 `frontend/index.html`

```html
<!doctype html>
<html lang="zh">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Zilt Todo</title>
  <link rel="stylesheet" href="/styles.css">
</head>
<body>
  <main class="app">
    <h1>待办清单</h1>
    <form id="form" class="row">
      <input id="input" type="text" placeholder="输入待办，回车添加" autocomplete="off" />
      <button type="submit">添加</button>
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
  // store.set 会把值转成字符串保存：数组务必先 JSON.stringify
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
    del.textContent = '删除';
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
  // 调第 2 步写的 Zig 命令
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
  // 调后端命令弹系统原生通知（失败不影响主流程）
  window.zilt.invoke('notifyMe', { title: '待办已添加', body: text }).catch(() => {});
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

保存后回到终端执行 `zig build run`（前端改动无需额外构建步骤，`vanilla` 模板的 `frontend/` 会被直接内嵌进二进制）。试试添加几条待办、勾选、删除，然后关闭应用再启动——数据还在。

> 为什么 `store` 可以直接调？因为它属于 Zilt 的[内置能力](/guide/data-storage-network)：前端调 `window.zilt.store.*` → 后端写入应用数据目录的 `store.json`，不需要你在 Zig 里写任何胶水代码。其它常用内置能力（`fs`、`sql`、`http`、`dialog` 等）用法见 [数据存储、文件与网络](/guide/data-storage-network)。

## 第 4 步：接入托盘、全局快捷键与原生通知

现在把应用变成「常驻托盘的小工具」：

- 关窗口不退出，缩到系统托盘（模板已默认 `.close_to_tray = true`）；
- 右键托盘菜单可以「显示主窗口」或「退出」；
- 在任意程序里按 `Ctrl+Shift+N` 把待办应用唤回前台并聚焦输入框。

### 4.1 修改 `src/main.zig` 的 `Config`

把 `main.zig` 里的 `config` 改成下面这样（新增 `tray.menu` 与 `hotkeys`）：

```zig
pub fn main() !void {
    const config: zilt.Config = .{
        .commands = app.commands,
        .events = app.events,
        .assets = &app.assets,
        .security = app.security,
        // 运行时身份与打包元数据同源（数据目录/单实例均由此派生）
        .app_id = meta.app_id,
        .single_instance_key = meta.single_instance_key,
        .title = comptime std.fmt.comptimePrint("{s}", .{meta.app_name}),
        .width = 1000,
        .height = 700,
        .url = "https://zilt.app/index.html",
        .tray = .{
            .tooltip = comptime std.fmt.comptimePrint("{s}", .{meta.app_name}),
            .menu = &.{
                .{ .label = "显示主窗口", .id = "show-main" },
                .{ .label = "退出", .id = "quit-app" },
            },
        },
        .hotkeys = &.{
            // key 编译期校验：仅支持 "A"-"Z"、"0"-"9"、"F1"-"F12"
            .{ .id = "quick-add", .key = "N", .ctrl = true, .shift = true },
        },
        .close_to_tray = true,
        .single_instance = true,
    };
    try zilt.run(comptime flavor.window.apply(config));
}
```

### 4.2 在 `frontend/main.js` 末尾追加事件监听

托盘菜单点击和全局热键都通过事件通知前端（`menu` 事件的 `id` 就是菜单项声明的 `id`）：

```js
// 托盘菜单 / 顶部菜单栏叶子项点击都会触发 'menu' 事件
window.zilt.on('menu', async (e) => {
  if (e.id === 'show-main') {
    await window.zilt.window.show();
    await window.zilt.window.focus();
  } else if (e.id === 'quit-app') {
    await window.zilt.invoke('exitApp', {});
  }
});

// 全局快捷键触发 'hotkey' 事件
window.zilt.on('hotkey', (e) => {
  if (e.id === 'quick-add') {
    document.getElementById('input').focus();
  }
});
```

再执行 `zig build run` 验证：

1. 点击窗口关闭按钮 → 窗口消失但应用仍在托盘；
2. 右键托盘图标 → 出现「显示主窗口」和「退出」；
3. 按 `Ctrl+Shift+N` → 窗口从托盘弹出并聚焦输入框（若被系统或其他软件占用会注册失败，换一个组合即可）；
4. 添加一条待办 → 右下角出现系统原生通知。

更多托盘附着弹窗、动态菜单、右键上下文菜单、深链接与文件关联、单实例参数转发，见 [托盘、菜单、快捷键与深链接](/guide/menus-tray-hotkeys)。

## 第 5 步：收紧权限 ACL

模板为了开箱即用，在 `src/app_config.zig` 里给主窗口放了 `"*"`（允许调用所有命令、收发所有事件）。**发布前应该收敛为显式白名单**——这正是 Zilt [默认 fail-closed 安全模型](/guide/security-acl) 的用法。

把 `src/app_config.zig` 的 `base_security` 改成：

```zig
const base_security: zilt.security.Options = .{ .capabilities = &.{.{
    .name = "main-local",
    .windows = &.{"main"},
    .commands = &.{
        // 自定义命令（src/commands.zig 里的 pub fn 名）
        "todoSummary",
        "notifyMe",
        "exitApp",
        // 前端用到的内置能力底层路由（查不到名字时用 window.zilt.commands.metadata()）
        "__zilt.store",
        "__zilt.window",
    },
    .events = &.{},                 // 前端没有 emit 事件给后端
    .receive_events = &.{ "menu", "hotkey" }, // 允许前端 on 订阅的事件
}} };
```

保持 `pub const security: zilt.security.Options = flavor.security.apply(base_security);` 不变。重新 `zig build run` 验证：添加/勾选/删除待办、托盘菜单、快捷键都应正常。

::: warning 碰到 `PermissionDenied`？
- 报错说明某个能力没在白名单里：检查 `.commands` / `.receive_events` / `.events`；
- 内置能力的底层路由名形如 `__zilt.store`、`__zilt.fs`、`__zilt.window`、`__zilt.dialog`，它们同样占 `.commands` 名单；
- 文件、HTTP、子进程还需要资源级 `scopes`（如 `fs:documents/**`、`http:https://api.example.com/*`、`shell:git`），见 [安全模型与权限 ACL](/guide/security-acl)。
:::

## 第 6 步：换成你自己的应用名、图标与版本

编辑 `src/project.zig`：

```zig
pub const app_name = "Zilt Todo";
pub const publisher = "Your Name";
pub const version = "0.1.0";
pub const app_id = "com.example.ziltodo";   // 影响数据目录与单实例标识
pub const exe_name = "zilt-todo.exe";      // Windows 可执行文件名
pub const icon: ?[]const u8 = "frontend/app.ico"; // null = 内置 Zig 图标
```

准备一张正方形 PNG（建议 256×256 或更大），用 `zilt` CLI 生成多尺寸 `.ico`（避免 Windows 任务栏/安装器图标模糊）：

```sh
# zilt 为框架仓库 `zig build` 后生成在 zig-out/bin/ 的 CLI
zilt icon assets/logo.png -o frontend/app.ico --sizes 16,32,48,256
```

重新 `zig build run` 后，标题、任务栏/托盘图标、Windows 可执行文件资源都会换成你的图标（字体/颜色想调继续改 CSS 即可）。

> 想让开发版与正式版用不同应用名、不同数据目录和更新通道？`zilt.dev.json` / `zilt.beta.json` / `zilt.prod.json` 与 `zilt.config.json` 的 flavor 机制会按环境覆盖 `app_name` / `app_id` / `update_channel`，详见 [快速开始 §3.2](/guide/getting-started)。

## 第 7 步：打包分发

确认 `zig build run` 一切正常后，在项目根目录运行：

```sh
# Windows：产出 dist/<名称>.zip 便携包 + dist/<名称>-setup.exe NSIS 安装器
zig build bundle

# Linux：产出 .deb、AppDir、squashfs、flatpak 目录、rpm spec、AppImage 构建脚本等到 dist/
zig build pack
```

- 产物默认输出到项目根的 `dist/`（Linux 可用环境变量 `ZILT_PACK_OUT=<目录>` 修改）；
- 打包使用 ReleaseSafe 构建，Windows 产物为 GUI 子系统（运行时不会弹出控制台窗口）；
- macOS 的 Universal `.app` / DMG / 公证 / MAS 流程，以及各平台代码签名、自动更新器配置与密钥生成，见 [打包、签名与自动更新](/guide/packaging-updates)；
- 安装包未做商业签名时可能触发 Windows SmartScreen / macOS Gatekeeper 提示，处理方式见 [常见问题与故障排查](/guide/faq)。

## 第 8 步：接下来可以做什么

你已经走完了一个 Zilt 桌面应用的完整闭环。下一步按兴趣选一个方向继续：

- **加一个更新器**：让你的 Todo 支持从 GitHub Releases 检查更新、验签、差分下载与失败回滚 → [打包、签名与自动更新](/guide/packaging-updates)
- **做无边框标题栏 / 多窗口 / 子 WebView 分栏** → [多窗口、子 WebView 与窗口外观实战](/guide/windows-webviews)
- **换成 Vue / React / Svelte + TypeScript 绑定** → [快速开始 §2](/guide/getting-started)、[命令与前后端 IPC §2](/guide/commands-ipc)
- **把 Todo 能力暴露给 AI Agent（MCP）**：你在 `commands.zig` 写的 `todoSummary` 等函数会自动成为 MCP 工具 → [移动端、MCP 与调试 §2](/guide/mobile-mcp-agent)
- **做 iOS / Android 移动版** → [移动端、MCP 与调试](/guide/mobile-mcp-agent)
- **写插件扩展宿主** → [插件体系](/guide/plugins)
- **查 API 名称、配置字段、事件清单** → [API 速查与配置手册](/guide/api-cheatsheet)

遇到报错先查 [常见问题与故障排查](/guide/faq)，还没解决就到 [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) 提问（别忘了附上 `zilt doctor` 输出和最小复现）。
