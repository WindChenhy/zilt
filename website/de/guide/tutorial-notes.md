---
i18nFallback: true
---

# Notes App (Vanilla Template)

::: info Übersetzung ausstehend
Diese Seite wurde noch nicht ins Deutsche übersetzt: **Der folgende Text ist das englische Original**. Du kannst die Übersetzung direkt über den Button „Diese Seite auf GitHub bearbeiten“ unten auf der Seite unterstützen. Entferne nach der Übersetzung diesen Hinweis sowie `i18nFallback: true` aus dem Frontmatter.
:::

Build a two-pane notes app with native file dialogs, JSON import/export, and debounced autosave.

In this tutorial you'll build an Apple Notes–style desktop app from scratch with Zilt 1.0.1's `vanilla` template, covering backend commands, native file dialogs, JSON persistence, and modern desktop UI patterns.

## What you'll build

- A complete notes app with create, edit, delete, and search
- An Apple Notes–style two-pane layout (sidebar list + editor)
- 500ms debounced autosave while typing (`window.zilt.store`, survives restarts)
- Export notes to `notes.json` and import from `notes.json` via **native save/open dialogs**
- Live character / word count in the editor footer (computed by a Zig backend command)
- Finally, tighten the default `"*"` permissions to an explicit whitelist and package the app

## What you'll learn

- Writing Zig commands with arguments and return values in `src/commands.zig` (`noteStats`, `exportNotes`, `importNotes`)
- Calling native file dialogs with `ctx.saveFile` / `ctx.openFile` and reading/writing the chosen path in Zig
- Debounced autosave (500ms) and startup restore with `window.zilt.store`
- Building a two-pane desktop UI and empty states with plain CSS
- Tightening capability ACL from `"*"` to a minimal command whitelist

## Prerequisites

Completed [Getting Started §1](/de/guide/getting-started): install **Zig 0.17.1** and platform deps, and run `zig build` once in the framework repo root (produces `zig-out/bin/zilt`).

## 1. Create the project and run it

```sh
# macOS / Linux
./zig-out/bin/zilt new ../zilt-notes -t vanilla -n zilt-notes

# Windows PowerShell / CMD
.\zig-out\bin\zilt.exe new ..\zilt-notes -t vanilla -n zilt-notes

cd ../zilt-notes      # Windows: cd ..\zilt-notes
zig build run
```

The `vanilla` template has no npm dependencies or frontend build step: `frontend/` is the final asset directory, so edit and run `zig build run` directly. Take a quick look at the template's `src/commands.zig` (`greet` / `notifyMe` / `pickFile` / `exitApp`).

## 2. Write the backend commands

Append the following three commands and two file helpers to `src/commands.zig` (keep the template's built-in commands):

```zig
/// Counts non-whitespace characters and words (shown in the editor status bar).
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
            // CJK wide characters count as one word each
            words += 1;
            in_word = false;
        }
    }
    return .{ .chars = chars, .words = words };
}

/// Exports all notes as JSON (native save dialog → writes chosen path; cancel returns path=null).
pub fn exportNotes(ctx: Context, args: struct { json: []const u8 }) !struct { path: ?[]const u8 } {
    const path = (try ctx.saveFile(ctx.allocator, .{
        .title = "Export Notes",
        .default_name = "notes.json",
    })) orelse return .{ .path = null };
    try writeFileAbsolute(path, args.json);
    return .{ .path = path };
}

/// Imports a JSON file (native open dialog → returns file contents; cancel returns null).
pub fn importNotes(ctx: Context, args: struct {}) !struct { path: ?[]const u8, json: ?[]const u8 } {
    _ = args;
    const path = (try ctx.openFile(ctx.allocator, .{ .title = "Import Notes" })) orelse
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

Key points:

- `ctx.saveFile` / `ctx.openFile` show the native dialogs and return the chosen path (or `null` on cancel); values allocated from `ctx.allocator` need no manual free.
- The user may pick any path (Desktop, Documents, removable drive), so reading/writing happens in Zig and does not consume any frontend `fs` scope;
- `std.Io.Threaded` is created per call for synchronous file I/O (same pattern the framework uses internally);
- The function name is the frontend `invoke` name; argument keys stay `snake_case` (in a TypeScript template `zig build gen` would produce typed wrappers like `exportNotes(json: string)`).

## 3. Frontend markup and styles

Replace `frontend/index.html` with:

```html
<!doctype html>
<html lang="en">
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
        <h1>Notes</h1>
        <button id="new-note" class="primary">New Note</button>
      </header>
      <input id="search" class="search" type="search" placeholder="Search notes" />
      <ul id="note-list" class="list"></ul>
      <footer class="side-foot">
        <button id="export-btn">Export</button>
        <button id="import-btn">Import</button>
      </footer>
    </aside>
    <main class="editor">
      <div id="empty" class="empty">
        <h2>No note selected</h2>
        <p>Select a note from the list or click “New Note”.</p>
      </div>
      <section id="pane" class="pane hidden">
        <div class="pane-head">
          <input id="title" class="title" type="text" placeholder="Title" />
          <button id="delete-btn" class="danger">Delete</button>
        </div>
        <textarea id="content" class="content" placeholder="Start writing…" spellcheck="false"></textarea>
        <footer class="pane-foot">
          <span id="stats">0 chars · 0 words</span>
          <span id="status">Not saved yet</span>
        </footer>
      </section>
    </main>
  </div>
  <script src="/main.js"></script>
</body>
</html>
```

Replace `frontend/styles.css` with:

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
body { margin: 0; font-family: system-ui, -apple-system, "Segoe UI", sans-serif; color: var(--text); background: #fff; }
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

## 4. Frontend logic: persistence, debounce and import/export

Replace `frontend/main.js` with:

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
const noteTitle = (n) => n.title.trim() || 'Untitled note';

function noteSnippet(note) {
  const s = note.content.replace(/\s+/g, ' ').trim();
  return s ? (s.length > 42 ? `${s.slice(0, 42)}…` : s) : 'No content yet';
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
    li.textContent = q ? 'No matching notes' : 'No notes yet — click “New Note” to start';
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
  flushSave(); // flush pending edits before switching away
  activeId = id;
  renderList();
  renderEditor();
}

function createNote() {
  flushSave();
  const note = { id: uid(), title: '', content: '', updatedAt: now() };
  notes.unshift(note);
  activeId = note.id;
  persistNow(); // save new notes immediately so empty notes are not lost
  renderList();
  renderEditor();
  $('title').focus();
}

function updateActive(patch) {
  const note = activeNote();
  if (!note) return;
  Object.assign(note, patch, { updatedAt: now() });
  $('status').textContent = 'Editing…';
  renderList();
  scheduleSave();
}

function scheduleSave() {
  clearTimeout(saveTimer);
  saveTimer = setTimeout(flushSave, 500); // 500ms debounce: write after typing stops
}

async function persistNow() {
  await window.zilt.store.set(STORAGE_KEY, JSON.stringify(notes));
  $('status').textContent = `Saved ${new Date().toLocaleTimeString()}`;
}

function flushSave() {
  if (saveTimer) {
    clearTimeout(saveTimer);
    saveTimer = null;
  }
  const seq = ++dirtySeq;
  persistNow().catch(() => {
    if (seq === dirtySeq) $('status').textContent = 'Save failed';
  });
}

function refreshStats(content) {
  clearTimeout(statsTimer);
  statsTimer = setTimeout(async () => {
    try {
      // Call the Zig backend command for char / word counts
      const { chars, words } = await window.zilt.invoke('noteStats', { content });
      $('stats').textContent = `${chars} chars · ${words} words`;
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
    // Backend opens the native save dialog and writes the chosen path
    const res = await window.zilt.invoke('exportNotes', { json: JSON.stringify(notes, null, 2) });
    if (res.path) $('status').textContent = `Exported: ${res.path}`;
  } catch {
    $('status').textContent = 'Export failed';
  }
}

async function importNotes() {
  try {
    // Backend opens the native open dialog and returns the file contents
    const res = await window.zilt.invoke('importNotes', {});
    if (!res.json) return; // cancelled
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
    $('status').textContent = `Imported ${notes.length} notes`;
  } catch {
    $('status').textContent = 'Import failed: choose a valid notes.json';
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
  $('status').textContent = notes.length ? 'Ready' : 'Create a note to get started';
}

window.addEventListener('DOMContentLoaded', init);
```

Key patterns:

- **Debounced autosave**: each keystroke only resets the 500ms timer, so `window.zilt.store.set` runs once after typing stops; `flushSave()` runs before switching/creating notes so the last edit is never lost;
- **Live feedback**: the status bar shows the save time after success; word stats run `invoke('noteStats')` after a 120ms debounce and are computed in Zig;
- **Import/export**: the frontend only serializes JSON and validates the structure; path selection and file I/O are handled by the Zig commands.

## 5. Run and verify

```sh
zig build run
```

Checklist:

1. Click **New Note**, type a title and body → the sidebar updates title/snippet/time live; the footer shows “Editing…” → after 500ms it becomes “Saved HH:mm:ss”;
2. Quit and relaunch → notes are still there (`store` persists in the app data directory);
3. Type mixed text → the char/word counter updates live;
4. Click **Export** → the native save dialog appears, save as `notes.json`; delete all notes, click **Import** and choose that file → notes are restored;
5. Use the search box to filter by title or body; click **Delete** to remove the current note.

## 6. Tighten the permission ACL

The template gives the main window `"*"`. Replace `base_security` in `src/app_config.zig` with an explicit whitelist:

```zig
const base_security: zilt.security.Options = .{ .capabilities = &.{.{
    .name = "main-local",
    .windows = &.{"main"},
    .commands = &.{
        // Zig commands used by this tutorial
        "noteStats",
        "exportNotes",
        "importNotes",
        // Underlying route of the built-in used for persistence
        "__zilt.store",
    },
    .events = &.{},
    .receive_events = &.{},
}} };
```

Run `zig build run` again and verify create / edit / search / import / export still work. Any missing command returns `PermissionDenied` (see [FAQ & Troubleshooting](/de/guide/faq)).

## 7. Package and next steps

```sh
# Windows: produces zip + NSIS installer under dist/
zig build bundle

# Linux: produces deb, AppDir, rpm spec, AppImage build script under dist/
zig build pack
```

For macOS packaging, code signing and auto-updates see [Packaging & Updates](/de/guide/packaging-updates).

Go further:

- Switch notes to SQLite and support image attachments: [Data, Storage, Files & Network](/de/guide/data-storage-network)
- Port the UI to Vue / React / Svelte with typed bindings: [Todo List (React + TypeScript)](/de/guide/tutorial-react-todo)
- Add a tray icon + global hotkey to summon a quick-note window: [Tray, Menus, Hotkeys & Deep Links](/de/guide/menus-tray-hotkeys)
- Look up APIs, config fields and events: [API & Config Cheatsheet](/de/guide/api-cheatsheet) · Back to [Tutorials Overview](/de/guide/tutorials)

