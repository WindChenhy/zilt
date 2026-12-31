---
i18nFallback: true
---

# Tutorial: Your First Complete App

::: info Übersetzung ausstehend
Diese Seite wurde noch nicht ins Deutsche übersetzt: **Der folgende Text ist das englische Original**. Du kannst die Übersetzung direkt über den Button „Diese Seite auf GitHub bearbeiten“ unten auf der Seite unterstützen. Entferne nach der Übersetzung diesen Hinweis sowie `i18nFallback: true` aus dem Frontmatter.
:::

In this single tutorial you will build a desktop app you could actually use every day: **Zilt Todo (a todo list)**. Step by step you will:

create a project and run it → write a Zig backend command → build the frontend and persist data → add a tray icon and a global hotkey → tighten the permission ACL → set your app name, icon and version → package an installer.

Every step provides **complete copy-paste code**; follow the links when you want the deeper story behind a concept. All APIs below are verified against Zilt 1.0.1 sources and templates.

::: tip Prerequisites
Finish [Getting Started §1](/de/guide/getting-started): install **Zig 0.17.1** and platform dependencies, then run `zig build` once inside the framework repository (which produces the `zig-out/bin/zilt` CLI).
:::

## Step 1: Create a Project and Run It

Run this from the **framework repository root** (`zilt new` reads framework sources and templates from the current repo):

```sh
# macOS / Linux
./zig-out/bin/zilt new ../zilt-todo -t vanilla -n zilt-todo

# Windows PowerShell / CMD
.\zig-out\bin\zilt.exe new ..\zilt-todo -t vanilla -n zilt-todo

cd ../zilt-todo      # Windows: cd ..\zilt-todo
zig build run
```

You should see a window titled **Zilt Todo** with the template's `greet → Zig`, `System Notification`, and `Open File…` buttons — that means frontend, Zig backend and IPC are all wired up.

- We pick the `vanilla` template: **zero build step**, `frontend/` is the final asset directory, and `zig build run` picks up your edits directly. That keeps the focus on Zilt's core mechanics first.
- Want Vue / React / Svelte instead? Use the matching template name (e.g. `-t react-ts`), then run `cd frontend && npm install`, `zig build frontend`, and finally `zig build run`. The rest of the tutorial is identical in concept.
- For the full generated file map, see [Learning Path & Core Concepts](/de/guide/learning-path).

## Step 2: Write Your First Backend Command

The template's `src/commands.zig` already includes `greet`, `notifyMe`, `pickFile`, `exitApp`. Now add a real command for the todo app: `todoSummary`, which computes and returns a summary string in Zig.

Open `src/commands.zig` and append:

```zig
/// Computes a summary line from the total and completed counts sent by the frontend.
/// Argument keys (total / done) are exactly the JSON keys passed to invoke — keep snake_case.
pub fn todoSummary(ctx: Context, args: struct { total: u32, done: u32 }) !struct { text: []const u8 } {
    const pending = args.total -| args.done; // saturating subtraction: never underflows if done > total
    const text = try std.fmt.allocPrint(
        ctx.allocator,
        "{d} total · {d} pending · {d} done",
        .{ args.total, pending, args.done },
    );
    return .{ .text = text };
}
```

Key points (details in [Commands & IPC](/de/guide/commands-ipc)):

- Every `pub fn (ctx, args) !Return` in `src/commands.zig` automatically becomes an invokable command; the function name is the command name.
- Dynamic strings must be allocated with `ctx.allocator` (`std.fmt.allocPrint`); never return stack buffers.
- Returning an error from `!T` rejects the frontend Promise; for expected business failures prefer returning a `{ ok, reason }` struct.

You can run `zig build test` now (the template runs framework and tool unit tests). For TypeScript templates, `zig build gen` also gives you a typed `todoSummary(total, done)` wrapper in `frontend/bindings/zilt.ts`.

## Step 3: Frontend UI and Persistence

Replace the template files under `frontend/` with the three files below. The app logic is simple: add via input, toggle via checkbox, delete via button, show summary at the bottom; data is persisted by `window.zilt.store` in the app data directory (it survives restarts).

### 3.1 `frontend/index.html`

```html
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Zilt Todo</title>
  <link rel="stylesheet" href="/styles.css">
</head>
<body>
  <main class="app">
    <h1>Todo List</h1>
    <form id="form" class="row">
      <input id="input" type="text" placeholder="Add a todo and press Enter" autocomplete="off" />
      <button type="submit">Add</button>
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
  // store.set stringifies values: always JSON.stringify arrays/objects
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
    del.textContent = 'Delete';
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
  // Invoke the Zig command from step 2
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
  // Invoke the backend command for a native notification (failure must not break the flow)
  window.zilt.invoke('notifyMe', { title: 'Todo added', body: text }).catch(() => {});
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

Save and run `zig build run` again (no extra frontend build step for `vanilla`: `frontend/` is embedded directly). Add a few todos, toggle them, delete one, close and reopen the app — your data is still there.

> Why does `store` work without any Zig code? It's a [built-in capability](/de/guide/data-storage-network): `window.zilt.store.*` writes to `store.json` in the app data directory on the backend. Other built-ins (`fs`, `sql`, `http`, `dialog`…) work the same way — see [Data, Storage, Files & Network](/de/guide/data-storage-network).

## Step 4: Tray, Global Hotkey and Native Notifications

Now turn the app into a "tray-resident utility":

- Closing the window hides it to the tray instead of quitting (the template already sets `.close_to_tray = true`).
- Right-clicking the tray icon shows a menu with "Show Main Window" and "Quit".
- Pressing `Ctrl+Shift+N` anywhere brings the app back and focuses the input.

### 4.1 Update `Config` in `src/main.zig`

Change the `config` in `main.zig` to the following (adds `tray.menu` and `hotkeys`):

```zig
pub fn main() !void {
    const config: zilt.Config = .{
        .commands = app.commands,
        .events = app.events,
        .assets = &app.assets,
        .security = app.security,
        // Runtime identity shares the same source as packaging metadata (data dir / single instance)
        .app_id = meta.app_id,
        .single_instance_key = meta.single_instance_key,
        .title = comptime std.fmt.comptimePrint("{s}", .{meta.app_name}),
        .width = 1000,
        .height = 700,
        .url = "https://zilt.app/index.html",
        .tray = .{
            .tooltip = comptime std.fmt.comptimePrint("{s}", .{meta.app_name}),
            .menu = &.{
                .{ .label = "Show Main Window", .id = "show-main" },
                .{ .label = "Quit", .id = "quit-app" },
            },
        },
        .hotkeys = &.{
            // key is compile-time checked: only "A"-"Z", "0"-"9", "F1"-"F12"
            .{ .id = "quick-add", .key = "N", .ctrl = true, .shift = true },
        },
        .close_to_tray = true,
        .single_instance = true,
    };
    try zilt.run(comptime flavor.window.apply(config));
}
```

### 4.2 Append event listeners to `frontend/main.js`

Tray menu clicks and global hotkeys reach the frontend as events (the `id` field is the `id` you declared):

```js
// Leaf items in tray menus / menu bar both fire the 'menu' event
window.zilt.on('menu', async (e) => {
  if (e.id === 'show-main') {
    await window.zilt.window.show();
    await window.zilt.window.focus();
  } else if (e.id === 'quit-app') {
    await window.zilt.invoke('exitApp', {});
  }
});

// Global hotkeys fire the 'hotkey' event
window.zilt.on('hotkey', (e) => {
  if (e.id === 'quick-add') {
    document.getElementById('input').focus();
  }
});
```

Run `zig build run` and verify:

1. Click the window close button → the window disappears but the app stays in the tray;
2. Right-click the tray icon → "Show Main Window" and "Quit" appear;
3. Press `Ctrl+Shift+N` → the window pops back from the tray and focuses the input (if the combination is taken by the OS or another app, registration fails — pick another combo);
4. Add a todo → a native system notification appears.

For tray-attached popovers, dynamic menus, context menus, deep links / file associations and single-instance argument forwarding, see [Tray, Menus, Hotkeys & Deep Links](/de/guide/menus-tray-hotkeys).

## Step 5: Tighten the Permission ACL

For convenience the template gives the main window `"*"` in `src/app_config.zig` (all commands, all events). **Before shipping you should narrow it to an explicit whitelist** — that's how Zilt's [fail-closed security model](/de/guide/security-acl) is meant to be used.

Replace `base_security` in `src/app_config.zig` with:

```zig
const base_security: zilt.security.Options = .{ .capabilities = &.{.{
    .name = "main-local",
    .windows = &.{"main"},
    .commands = &.{
        // Custom commands (pub fn names in src/commands.zig)
        "todoSummary",
        "notifyMe",
        "exitApp",
        // Underlying routes of built-ins used by the frontend (use window.zilt.commands.metadata())
        "__zilt.store",
        "__zilt.window",
    },
    .events = &.{},                 // the frontend does not emit events to the backend
    .receive_events = &.{ "menu", "hotkey" }, // events the frontend may subscribe to with on
}} };
```

Keep `pub const security: zilt.security.Options = flavor.security.apply(base_security);` unchanged. Run `zig build run` again: adding/toggling/deleting todos, tray menu and hotkeys should all work.

::: warning Hit `PermissionDenied`?
- It means some capability is missing from the whitelist: check `.commands` / `.receive_events` / `.events`;
- Built-in routes look like `__zilt.store`, `__zilt.fs`, `__zilt.window`, `__zilt.dialog` and also count against `.commands`;
- Files, HTTP and subprocesses additionally need resource `scopes` (`fs:documents/**`, `http:https://api.example.com/*`, `shell:git`) — see [Security & ACL](/de/guide/security-acl).
:::

## Step 6: Your App Name, Icon and Version

Edit `src/project.zig`:

```zig
pub const app_name = "Zilt Todo";
pub const publisher = "Your Name";
pub const version = "0.1.0";
pub const app_id = "com.example.ziltodo";   // affects data directory and single-instance id
pub const exe_name = "zilt-todo.exe";      // Windows executable file name
pub const icon: ?[]const u8 = "frontend/app.ico"; // null = built-in Zig icon
```

Prepare a square PNG (256×256 or larger recommended) and convert it to a multi-size `.ico` with the `zilt` CLI (this avoids blurry taskbar / installer icons on Windows):

```sh
# zilt is the CLI produced by `zig build` in the framework repo (zig-out/bin/)
zilt icon assets/logo.png -o frontend/app.ico --sizes 16,32,48,256
```

After another `zig build run`, the title, taskbar/tray icon and Windows executable resources all use your icon (keep editing CSS for further visual tweaks).

> Want dev builds and release builds to use different app names, data directories and update channels? The flavor mechanism in `zilt.dev.json` / `zilt.beta.json` / `zilt.prod.json` and `zilt.config.json` overrides `app_name` / `app_id` / `update_channel` per environment — see [Getting Started](/de/guide/getting-started).

## Step 7: Package and Distribute

Once `zig build run` works, run from the project root:

```sh
# Windows: produces dist/<name>.zip portable archive + dist/<name>-setup.exe NSIS installer
zig build bundle

# Linux: produces .deb, AppDir, squashfs, flatpak dir, rpm spec, AppImage build script in dist/
zig build pack
```

- Artifacts go to the project's `dist/` by default (Linux output dir can be changed with `ZILT_PACK_OUT=<dir>`);
- Packaging builds ReleaseSafe; Windows executables use the GUI subsystem (no console window at runtime);
- For macOS Universal `.app` / DMG / notarization / MAS, plus code signing and updater keys on every platform, see [Packaging & Updates](/de/guide/packaging-updates);
- Unsigned installers may trigger Windows SmartScreen / macOS Gatekeeper — see [FAQ & Troubleshooting](/de/guide/faq).

## Step 8: Where to Go Next

You have completed a full Zilt desktop app loop. Pick a direction:

- **Add an updater**: signed updates from GitHub Releases with delta patches and rollback → [Packaging & Updates](/de/guide/packaging-updates)
- **Frameless titlebar / multi-window / child WebView panes** → [Windows & WebViews](/de/guide/windows-webviews)
- **Switch to Vue / React / Svelte + TypeScript bindings** → [Getting Started](/de/guide/getting-started), [Commands & IPC](/de/guide/commands-ipc)
- **Expose Todo capabilities to AI agents (MCP)**: commands like `todoSummary` automatically become MCP tools → [Mobile, MCP & Debugging](/de/guide/mobile-mcp-agent)
- **Build iOS / Android versions** → [Mobile, MCP & Debugging](/de/guide/mobile-mcp-agent)
- **Write plugins for the host** → [Plugins](/de/guide/plugins)
- **Look up API names, config fields, event lists** → [API & Config Cheatsheet](/de/guide/api-cheatsheet)

When something fails, check [FAQ & Troubleshooting](/de/guide/faq) first; if it's still not covered, ask in [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) (include your `zilt doctor` output and a minimal reproduction).

