# 笔记应用（Vanilla 模板）

构建一款支持原生文件对话框、JSON 导入导出与防抖自动保存的双栏笔记应用。

在本教程中，你将使用 Zilt 1.0.1 的 `vanilla` 模板从零构建一款仿 Apple Notes 的笔记应用，演示后端命令、原生文件对话框、JSON 数据持久化与现代桌面 UI 模式。

## 你将构建什么

- 一款具备创建、编辑、删除与搜索功能的完整笔记应用
- 仿 Apple Notes 的专业双栏布局（侧边栏列表 + 编辑器）
- 输入时 500ms 防抖自动保存（`window.zilt.store` 持久化，重启不丢）
- 通过**原生保存 / 打开对话框**把笔记导出为 `notes.json`、从 `notes.json` 导入
- 编辑器底部实时显示字数 / 词数统计（由 Zig 后端命令计算）
- 最后把默认的 `"*"` 权限收敛为显式白名单并打包分发

## 你将学到什么

- 在 `src/commands.zig` 写带参数与返回值的 Zig 命令（`noteStats`、`exportNotes`、`importNotes`）
- 用 `ctx.saveFile` / `ctx.openFile` 调用原生文件对话框，并用 Zig 读写用户所选路径
- 用 `window.zilt.store` 做防抖自动保存（500ms）与启动恢复
- 用纯 CSS 实现双栏桌面界面与空状态
- 把 capability ACL 从 `"*"` 收敛为最小命令白名单

## 前置条件

已完成 [快速开始 §1](/zh-tw/guide/getting-started)：安装 **Zig 0.17.1** 与平台依赖，并在框架仓库根目录执行过 `zig build`（生成 `zig-out/bin/zilt`）。

## 1. 创建项目并跑起来

```sh
# macOS / Linux
./zig-out/bin/zilt new ../zilt-notes -t vanilla -n zilt-notes

# Windows PowerShell / CMD
.\zig-out\bin\zilt.exe new ..\zilt-notes -t vanilla -n zilt-notes

cd ../zilt-notes      # Windows: cd ..\zilt-notes
zig build run
```

`vanilla` 模板没有 npm 依赖与前端构建步骤：`frontend/` 目录就是最终资产目录，改完直接 `zig build run` 即可。先熟悉一下模板自带的 `src/commands.zig`（`greet` / `notifyMe` / `pickFile` / `exitApp`）。

## 2. 写后端命令

在 `src/commands.zig` 末尾追加下面三个命令与两个文件读写辅助函数（模板自带的命令可以保留）：

```zig
/// 统计笔记的非空白字符数与词数（编辑区状态栏）。
pub fn noteStats(_: Context, args: struct { content: []const u8 }) !struct { chars: u32, words: u32 } {
    var chars: u32 = 0;
    var words: u32 = 0;
    var in_word = false;
    var it = std.unicode.Utf8View.initUnchecked(args.content).iterator();
    while (it.nextCodepoint()) |cp| {
        const is_space = cp == ' ' or cp == '\t' or cp == '\n' or cp == '\r';
        if (is_space) {
            in_word = false;
            continue;
        }
        chars += 1;
        if (cp < 0x80) {
            if (!in_word) {
                words += 1;
                in_word = true;
            }
        } else {
            // 中文 / 日文等宽字符按单字计词
            words += 1;
            in_word = false;
        }
    }
    return .{ .chars = chars, .words = words };
}

/// 导出全部笔记为 JSON 文件（原生保存对话框 → 写入所选路径；取消返回 path=null）。
pub fn exportNotes(ctx: Context, args: struct { json: []const u8 }) !struct { path: ?[]const u8 } {
    const path = (try ctx.saveFile(ctx.allocator, .{
        .title = "导出笔记",
        .default_name = "notes.json",
    })) orelse return .{ .path = null };
    try writeFileAbsolute(path, args.json);
    return .{ .path = path };
}

/// 导入 JSON 文件（原生打开对话框 → 返回文件内容给前端解析；取消返回 null）。
pub fn importNotes(ctx: Context, args: struct {}) !struct { path: ?[]const u8, json: ?[]const u8 } {
    _ = args;
    const path = (try ctx.openFile(ctx.allocator, .{ .title = "导入笔记" })) orelse
        return .{ .path = null, .json = null };
    const data = try readFileAbsolute(ctx.allocator, path);
    return .{ .path = path, .json = data };
}

fn writeFileAbsolute(path: []const u8, data: []const u8) !void {
    var threaded: std.Io.Threaded = .init(std.heap.page_allocator, .{});
    defer threaded.deinit();
    try std.Io.Dir.cwd().writeFile(threaded.io(), .{ .sub_path = path, .data = data });
}

fn readFileAbsolute(alloc: std.mem.Allocator, path: []const u8) ![]u8 {
    var threaded: std.Io.Threaded = .init(alloc, .{});
    defer threaded.deinit();
    return std.Io.Dir.cwd().readFileAlloc(threaded.io(), path, alloc, .limited(8 * 1024 * 1024));
}
```

要点：

- `ctx.saveFile` / `ctx.openFile` 弹出系统原生对话框并返回用户选择的路径（取消返回 `null`）；`ctx.allocator` 管理的返回值无需手动释放；
- 用户选择的路径可能是任意位置（桌面、文档、U 盘），因此文件读写直接放在 Zig 后端完成，不占用前端的 `fs` scope；
- `std.Io.Threaded` 创建的 io 只在本次调用内用于同步读写文件（与框架内部文件实现一致）；
- 命令名就是前端 `invoke` 的名字；参数键名保持 `snake_case`（若用 TypeScript 模板，执行 `zig build gen` 可得到 `exportNotes(json: string)` 这样的类型化包装）。

## 3. 前端页面与样式

把 `frontend/index.html` 替换为：

```html
<!doctype html>
<html lang="zh">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Zilt Notes</title>
  <link rel="stylesheet" href="/styles.css">
</head>
<body>
  <div class="layout">
    <aside class="sidebar">
      <header class="side-head">
        <h1>笔记</h1>
        <button id="new-note" class="primary">新建笔记</button>
      </header>
      <input id="search" class="search" type="search" placeholder="搜索笔记" />
      <ul id="note-list" class="list"></ul>
      <footer class="side-foot">
        <button id="export-btn">导出</button>
        <button id="import-btn">导入</button>
      </footer>
    </aside>
    <main class="editor">
      <div id="empty" class="empty">
        <h2>没有选中的笔记</h2>
        <p>从左侧选择一条笔记，或点击「新建笔记」。</p>
      </div>
      <section id="pane" class="pane hidden">
        <div class="pane-head">
          <input id="title" class="title" type="text" placeholder="标题" />
          <button id="delete-btn" class="danger">删除</button>
        </div>
        <textarea id="content" class="content" placeholder="开始写点什么…" spellcheck="false"></textarea>
        <footer class="pane-foot">
          <span id="stats">0 字 · 0 词</span>
          <span id="status">尚未保存</span>
        </footer>
      </section>
    </main>
  </div>
  <script src="/main.js"></script>
</body>
</html>
```

把 `frontend/styles.css` 替换为：

```css
:root {
  --sidebar: #f5f5f3;
  --line: #e3e3e0;
  --text: #1d1d1f;
  --muted: #86868b;
  --accent: #0a84ff;
  --active: #ffe58a;
}
* { box-sizing: border-box; }
html, body { height: 100%; }
body { margin: 0; font-family: system-ui, -apple-system, "PingFang SC", "Microsoft YaHei", sans-serif; color: var(--text); background: #fff; }
.hidden { display: none !important; }

.layout { display: flex; height: 100vh; }

.sidebar { width: 280px; flex: none; display: flex; flex-direction: column; background: var(--sidebar); border-right: 1px solid var(--line); }
.side-head { display: flex; align-items: center; justify-content: space-between; padding: 16px 14px 10px; }
.side-head h1 { font-size: 20px; margin: 0; }
.primary { background: var(--accent); color: #fff; border: none; border-radius: 8px; padding: 7px 12px; font-size: 13px; cursor: pointer; }
.primary:hover { filter: brightness(1.08); }
.search { margin: 0 14px 10px; padding: 7px 10px; border: 1px solid var(--line); border-radius: 8px; background: #fff; font-size: 13px; outline: none; }
.search:focus { border-color: var(--accent); }

.list { flex: 1; overflow-y: auto; list-style: none; margin: 0; padding: 0 8px 8px; }
.list-empty { color: var(--muted); font-size: 13px; padding: 18px 8px; text-align: center; }
.item { padding: 9px 10px; border-radius: 8px; cursor: pointer; display: flex; flex-direction: column; gap: 3px; }
.item + .item { margin-top: 2px; }
.item:hover { background: #ececea; }
.item.active { background: var(--active); }
.item strong { font-size: 14px; font-weight: 600; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.item .meta { font-size: 12px; color: #6e6e73; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }

.side-foot { display: flex; gap: 8px; padding: 10px 14px 14px; border-top: 1px solid var(--line); }
.side-foot button, .danger { border: 1px solid var(--line); background: #fff; border-radius: 8px; padding: 6px 12px; font-size: 13px; cursor: pointer; }
.side-foot button { flex: 1; }
.side-foot button:hover { border-color: #c7c7cc; }
.danger { color: #d70015; }
.danger:hover { background: #fff0f0; }

.editor { flex: 1; min-width: 0; display: flex; flex-direction: column; }
.empty { margin: auto; text-align: center; color: var(--muted); }
.empty h2 { font-size: 22px; font-weight: 500; margin: 0 0 6px; color: #6e6e73; }
.empty p { margin: 0; font-size: 14px; }

.pane { flex: 1; min-height: 0; display: flex; flex-direction: column; padding: 18px 24px 12px; }
.pane-head { display: flex; align-items: center; gap: 10px; margin-bottom: 8px; }
.title { flex: 1; border: none; outline: none; font-size: 24px; font-weight: 700; background: transparent; padding: 4px 0; }
.content { flex: 1; border: none; outline: none; resize: none; font-size: 15px; line-height: 1.7; font-family: inherit; color: var(--text); background: transparent; }
.pane-foot { display: flex; justify-content: space-between; border-top: 1px solid var(--line); padding-top: 8px; font-size: 12px; color: var(--muted); }
```

## 4. 前端逻辑：持久化、防抖与导入导出

把 `frontend/main.js` 替换为：

```js
const STORAGE_KEY = 'notes';

let notes = [];
let activeId = null;
let saveTimer = null;
let statsTimer = null;
let dirtySeq = 0;

const $ = (id) => document.getElementById(id);
const now = () => Date.now();
const uid = () =>
  typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function'
    ? crypto.randomUUID()
    : `${Date.now()}-${Math.random().toString(16).slice(2)}`;

const activeNote = () => notes.find((n) => n.id === activeId) ?? null;
const noteTitle = (n) => n.title.trim() || '无标题笔记';

function noteSnippet(note) {
  const s = note.content.replace(/\s+/g, ' ').trim();
  return s ? (s.length > 42 ? `${s.slice(0, 42)}…` : s) : '暂无内容';
}

function formatTime(ts) {
  const d = new Date(ts);
  const p = (n) => String(n).padStart(2, '0');
  return `${p(d.getMonth() + 1)}/${p(d.getDate())} ${p(d.getHours())}:${p(d.getMinutes())}`;
}

function renderList() {
  const q = $('search').value.trim().toLowerCase();
  const list = $('note-list');
  list.innerHTML = '';
  const visible = notes
    .filter((n) => !q || noteTitle(n).toLowerCase().includes(q) || n.content.toLowerCase().includes(q))
    .sort((a, b) => b.updatedAt - a.updatedAt);
  if (visible.length === 0) {
    const li = document.createElement('li');
    li.className = 'list-empty';
    li.textContent = q ? '没有匹配的笔记' : '还没有笔记，点击「新建笔记」开始';
    list.appendChild(li);
    return;
  }
  for (const note of visible) {
    const li = document.createElement('li');
    li.className = note.id === activeId ? 'item active' : 'item';
    const title = document.createElement('strong');
    title.textContent = noteTitle(note);
    const meta = document.createElement('span');
    meta.className = 'meta';
    meta.textContent = `${formatTime(note.updatedAt)} · ${noteSnippet(note)}`;
    li.append(title, meta);
    li.addEventListener('click', () => selectNote(note.id));
    list.appendChild(li);
  }
}

function renderEditor() {
  const note = activeNote();
  $('empty').classList.toggle('hidden', !!note);
  $('pane').classList.toggle('hidden', !note);
  if (!note) return;
  if ($('title').value !== note.title) $('title').value = note.title;
  if ($('content').value !== note.content) $('content').value = note.content;
  refreshStats(note.content);
}

function selectNote(id) {
  flushSave(); // 切走前先把未落盘的编辑保存
  activeId = id;
  renderList();
  renderEditor();
}

function createNote() {
  flushSave();
  const note = { id: uid(), title: '', content: '', updatedAt: now() };
  notes.unshift(note);
  activeId = note.id;
  persistNow(); // 新笔记立即保存，避免空笔记丢失
  renderList();
  renderEditor();
  $('title').focus();
}

function updateActive(patch) {
  const note = activeNote();
  if (!note) return;
  Object.assign(note, patch, { updatedAt: now() });
  $('status').textContent = '编辑中…';
  renderList();
  scheduleSave();
}

function scheduleSave() {
  clearTimeout(saveTimer);
  saveTimer = setTimeout(flushSave, 500); // 500ms 防抖：停止输入后才写
}

async function persistNow() {
  await window.zilt.store.set(STORAGE_KEY, JSON.stringify(notes));
  $('status').textContent = `已保存 ${new Date().toLocaleTimeString()}`;
}

function flushSave() {
  if (saveTimer) {
    clearTimeout(saveTimer);
    saveTimer = null;
  }
  const seq = ++dirtySeq;
  persistNow().catch(() => {
    if (seq === dirtySeq) $('status').textContent = '保存失败';
  });
}

function refreshStats(content) {
  clearTimeout(statsTimer);
  statsTimer = setTimeout(async () => {
    try {
      // 调 Zig 后端命令做字数 / 词数统计
      const { chars, words } = await window.zilt.invoke('noteStats', { content });
      $('stats').textContent = `${chars} 字 · ${words} 词`;
    } catch {
      $('stats').textContent = '';
    }
  }, 120);
}

async function deleteActive() {
  const note = activeNote();
  if (!note) return;
  notes = notes.filter((n) => n.id !== note.id);
  activeId = notes[0]?.id ?? null;
  await persistNow();
  renderList();
  renderEditor();
}

async function exportNotes() {
  try {
    // 后端弹原生保存对话框并写入所选路径
    const res = await window.zilt.invoke('exportNotes', { json: JSON.stringify(notes, null, 2) });
    if (res.path) $('status').textContent = `已导出：${res.path}`;
  } catch {
    $('status').textContent = '导出失败';
  }
}

async function importNotes() {
  try {
    // 后端弹原生打开对话框并读回文件内容
    const res = await window.zilt.invoke('importNotes', {});
    if (!res.json) return; // 用户取消
    const parsed = JSON.parse(res.json);
    if (!Array.isArray(parsed)) throw new Error('not an array');
    notes = parsed
      .filter((n) => n && typeof n === 'object')
      .map((n) => ({
        id: typeof n.id === 'string' ? n.id : uid(),
        title: typeof n.title === 'string' ? n.title : '',
        content: typeof n.content === 'string' ? n.content : '',
        updatedAt: typeof n.updatedAt === 'number' ? n.updatedAt : now(),
      }));
    activeId = notes[0]?.id ?? null;
    await persistNow();
    renderList();
    renderEditor();
    $('status').textContent = `已导入 ${notes.length} 条笔记`;
  } catch {
    $('status').textContent = '导入失败：请选择有效的 notes.json';
  }
}

async function init() {
  const raw = await window.zilt.store.get(STORAGE_KEY);
  try {
    notes = raw ? JSON.parse(raw) : [];
  } catch {
    notes = [];
  }
  activeId = notes[0]?.id ?? null;

  $('new-note').addEventListener('click', createNote);
  $('delete-btn').addEventListener('click', deleteActive);
  $('export-btn').addEventListener('click', exportNotes);
  $('import-btn').addEventListener('click', importNotes);
  $('search').addEventListener('input', renderList);
  $('title').addEventListener('input', (e) => updateActive({ title: e.target.value }));
  $('content').addEventListener('input', (e) => {
    updateActive({ content: e.target.value });
    refreshStats(e.target.value);
  });

  renderList();
  renderEditor();
  $('status').textContent = notes.length ? '已就绪' : '新建一条笔记开始吧';
}

window.addEventListener('DOMContentLoaded', init);
```

关键模式说明：

- **防抖自动保存**：每次输入只重置 500ms 定时器，停止输入后调用一次 `window.zilt.store.set`；切换笔记 / 新建笔记前先 `flushSave()`，避免丢最后一次编辑；
- **即时反馈**：保存成功后状态栏显示时间；字数统计 120ms 防抖后 `invoke('noteStats')`，由 Zig 统计并返回；
- **导入导出**：前端只负责序列化 JSON 与校验结构，路径选择与文件读写都由 Zig 命令完成。

## 5. 运行与验证

```sh
zig build run
```

按下面清单逐项确认：

1. 点击「新建笔记」，输入标题与正文 → 左侧列表实时出现标题/摘要/时间，底部状态栏显示「编辑中…」→ 500ms 后变为「已保存 HH:mm:ss」；
2. 关闭应用再启动 → 笔记仍在（`store` 持久化到应用数据目录）；
3. 输入中英文 → 编辑器右下角字数/词数实时更新；
4. 点击「导出」→ 弹出系统原生保存对话框，保存为 `notes.json`；删除所有笔记后点「导入」选择该文件 → 笔记恢复；
5. 使用搜索框按标题或正文过滤；点击「删除」移除当前笔记。

## 6. 收紧权限 ACL

模板默认给主窗口 `"*"`。把 `src/app_config.zig` 的 `base_security` 改为显式白名单：

```zig
const base_security: zilt.security.Options = .{ .capabilities = &.{.{
    .name = "main-local",
    .windows = &.{"main"},
    .commands = &.{
        // 本教程的 Zig 命令
        "noteStats",
        "exportNotes",
        "importNotes",
        // 前端用到的内置能力底层路由（数据持久化）
        "__zilt.store",
    },
    .events = &.{},
    .receive_events = &.{},
}} };
```

重新 `zig build run`，确认新建 / 编辑 / 搜索 / 导入导出仍全部正常。任何遗漏的命令都会返回 `PermissionDenied`（排查见 [常见问题与故障排查](/zh-tw/guide/faq)）。

## 7. 打包与后续

```sh
# Windows：dist/ 下生成 zip 与 NSIS 安装器
zig build bundle

# Linux：dist/ 下生成 deb、AppDir、rpm spec、AppImage 构建脚本等
zig build pack
```

macOS 打包、代码签名与自动更新见 [打包、签名与自动更新](/zh-tw/guide/packaging-updates)。

继续进阶：

- 把笔记改成 SQLite 存储、支持图片附件： [数据存储、文件与网络](/zh-tw/guide/data-storage-network)
- 改成 Vue / React / Svelte 前端（类型化绑定）： [待办清单（React + TypeScript）](/zh-tw/guide/tutorial-react-todo)
- 加一个常驻托盘 + 全局快捷键唤起的新笔记窗口： [托盘、菜单、快捷键与深链接](/zh-tw/guide/menus-tray-hotkeys)
- 查 API 名称、配置字段、事件：[API 速查与配置手册](/zh-tw/guide/api-cheatsheet) · 返回 [教程总览](/zh-tw/guide/tutorials)
