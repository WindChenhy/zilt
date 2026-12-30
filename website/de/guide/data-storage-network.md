---
i18nFallback: true
---

# Data, Storage, Files & Network APIs in Practice

::: info Übersetzung ausstehend
Diese Seite wurde noch nicht ins Deutsche übersetzt: **Der folgende Text ist das englische Original**. Du kannst die Übersetzung direkt über den Button „Diese Seite auf GitHub bearbeiten“ unten auf der Seite unterstützen. Entferne nach der Übersetzung diesen Hinweis sowie `i18nFallback: true` aus dem Frontmatter.
:::

This page covers the built-in native APIs you call directly from `window.zilt.*` — no custom Zig commands needed (subject to [ACL permissions](/de/guide/security-acl)). **All of them return Promises — always `await`.**

## 1. Key–Value Storage (`store`)

Persist small settings, preferences and recent file paths. Stored in `store.json` inside the app's data directory.

```js
await window.zilt.store.set('theme', 'dark'); // Values are coerced with String(value)!
await window.zilt.store.set('config', JSON.stringify({ fontSize: 14 })); // JSON.stringify objects yourself

const theme = await window.zilt.store.get('theme');
const cfg = JSON.parse((await window.zilt.store.get('config')) ?? '{}');
const keys = await window.zilt.store.keys();
const all = await window.zilt.store.all();
await window.zilt.store.remove('theme');
```

::: warning Encryption platform difference
`Config.store_encrypted = true` encrypts values with **Windows DPAPI (current-user scope)** (tagged with `dpapi:`). **On Linux there is no DPAPI — values are written in plaintext** (documented in source; libsecret is not wired yet). Don't rely on plaintext `store` for high-value secrets on Linux.
:::

## 2. Scoped Filesystem (`fs`)

Every `fs` method takes an optional `scope` parameter restricting which root directory is accessible. **Default `scope` is `'appData'`** (the app's private data directory).

| Scope | Directory |
|---|---|
| `'appData'` (default) | App data root (e.g. Windows `%LOCALAPPDATA%\<app_id>`) — safest default |
| `'appConfig'` / `'appCache'` | App config / cache directories |
| `'documents'` / `'downloads'` / `'desktop'` | User documents / downloads / desktop |
| `'pictures'` / `'videos'` / `'home'` / `'temp'` | Pictures / videos / user home / temp |
| `'exe'` | Directory containing the app executable |

Non-private scopes require a matching ACL scope rule (`"fs:documents/**"`) or runtime grant (`window.zilt.acl.grant('fs', 'documents/**')`) — see [Security & ACL](/de/guide/security-acl).

### Exact methods, encodings & return values

```js
// Write text (writes raw UTF-8 string bytes; returns true on success; default 32 MiB limit)
await window.zilt.fs.write('notes/a.txt', 'Hello Zilt');

// Read text: resolves directly to a STRING (default 32 MiB read limit, FileTooLarge above)
const text = await window.zilt.fs.read('notes/a.txt');

await window.zilt.fs.append('notes/a.txt', '\nmore text');
const ok = await window.zilt.fs.exists('notes/a.txt');         // true / false
const entries = await window.zilt.fs.readDir('notes');          // [{ name, dir, size }]
const info = await window.zilt.fs.stat('notes/a.txt');
await window.zilt.fs.mkdir('backup');
await window.zilt.fs.rename('notes/a.txt', 'notes/b.txt');
await window.zilt.fs.copy('notes/b.txt', 'backup/b-copy.txt'); // Source & target both checked against ACL
await window.zilt.fs.remove('notes/b.txt');                     // Boolean result
await window.zilt.fs.removeDir('backup');

// Map of available scope roots: { appData: "...", documents: "...", ... }
const roots = await window.zilt.fs.roots();
console.log('App data folder:', roots.appData);

// Explicit scope (requires matching scopes ACL rule)
await window.zilt.fs.write('todo.md', '# Todos', 'documents');
const content = await window.zilt.fs.read('todo.md', 'documents');
```

::: tip Binary & large files
`fs.read`/`write` are UTF-8 text semantics — don't feed raw binary garbage strings into them. For binary or large data:
1. **Streaming reads**: `fs.readStream(path, { chunkSize: 65536, scope })` streams base64 chunks via events, and `fs.watch(path, { scope, recursive })` emits `fsEvent` directory change events. Minimal fallback backends without streaming return `FsStreamNotAvailable` / `FsWatchNotAvailable`; desktop backends implement them.
2. **Native Zig processing for big files**: write a small Zig command using `std.Io` streams to avoid base64 overhead.
:::

## 3. Databases (`sql`): SQLite built-in, MySQL/PostgreSQL optional

```js
// Arg 1 `db`: SQLite file path, or connection DSN for MySQL/PostgreSQL
const db = 'app.db';

// Transactional migration: sets PRAGMA user_version for SQLite on success
await window.zilt.sql.migrate(db, 1, [
  `CREATE TABLE IF NOT EXISTS notes (
     id INTEGER PRIMARY KEY AUTOINCREMENT,
     title TEXT NOT NULL,
     body TEXT NOT NULL
   )`,
]);

// Execute writes (params are plain JS values)
await window.zilt.sql.execute(
  db,
  'INSERT INTO notes (title, body) VALUES (?, ?)',
  ['First note', 'Parameterized queries prevent SQL injection']
);

// Query rows
const rows = await window.zilt.sql.query(
  db,
  'SELECT id, title FROM notes WHERE title LIKE ? ORDER BY id DESC LIMIT ?',
  ['%note%', 20]
);
console.log(rows);
```

**Param mapping**: JS `number` → integer/real, `string` → text, `null` → null. You can also pass explicit tagged values like `{ int: 1 }`, `{ real: 1.5 }`, `{ text: 'x' }`.

For remote engines, pass a 4th `engine` argument `'mysql'`, `'postgresql'` (or `'postgres'`) and use a connection DSN as `db` (e.g. `'mysql://user:pass@host:3306/db'`). Non-SQLite migrations track versions in a `zilt_schema_migrations` table.

## 4. HTTP (`http`) — Native backend requests (no browser CORS)

### Standard requests

```js
const res = await window.zilt.http.request({
  url: 'https://api.example.com/items',
  method: 'POST',                 // Default 'GET'
  headers: { 'Content-Type': 'application/json', Authorization: 'Bearer token' }, // Or a 'K: V\n' string
  body: JSON.stringify({ name: 'demo' }),
  timeout_ms: 15000,              // Default 30000ms
  followRedirects: true,          // Default true
  // proxy: 'http://127.0.0.1:7890',
  // insecureTls: false,          // Ignore TLS cert errors for self-signed tests ONLY — never in production!
});
if (res.status >= 200 && res.status < 300) {
  const data = JSON.parse(res.body); // Resolves { status, body }
}
```

URLs must match an `http:` scope rule (e.g. `"http:https://api.example.com/*"`).

### Streaming downloads (chunk callbacks)

```js
const { status, bytes, chunks } = await window.zilt.http.stream(
  { url: 'https://example.com/big-file.bin', timeout_ms: 120000 },
  (chunkBytes, seq) => {
    // chunkBytes is Uint8Array; accumulate byte counts for progress bars
  }
);
// `bytes` is the complete Uint8Array, `chunks` is chunk count
```

### Multipart uploads & resumable uploads

```js
// Multipart/form-data upload (forces POST)
await window.zilt.http.upload({
  url: 'https://api.example.com/upload',
  parts: [
    { name: 'field1', data: 'hello' }, // Text part (encoding defaults to 'text')
    // Binary part: base64 string + explicit encoding: 'base64'
    // { name: 'file', filename: 'a.png', contentType: 'image/png', encoding: 'base64', data: base64Str },
  ],
  onProgress: (written, total) => console.log(`upload ${written}/${total}`),
});

// Resumable chunked upload (TUS-lite: PATCH + Upload-Offset, state persisted in appData across restarts)
try {
  await window.zilt.http.uploadResumable({
    url: 'https://upload.example.com/tus/123',
    path: '/absolute/path/to/big.mp4', // Absolute local file path (fs-scoped check)
    chunkSize: 64 * 1024,             // Default 65536
    onProgress: (written, total) => console.log(written, total),
  });
} catch (e) {
  // On interruption the error object carries persisted `offset`; calling again resumes from it
  console.error('Upload interrupted at offset =', e.offset);
}
```

::: info Upload progress differs by OS
On Windows `onProgress` reports real byte progress (~10Hz throttled). On Linux (libsoup3) there is no byte-level upload progress API, so you only get coarse 0/total frames. Show an indeterminate indicator on Linux.
:::

## 5. WebSocket (`ws`)

```js
const id = await window.zilt.ws.connect('wss://echo.websocket.org', {
  // headers: { Authorization: 'Bearer token' },
});

const off = window.zilt.ws.on(id, (evt) => {
  // Delivered via wsEvent; evt.kind is 'open' | 'message' | 'close' | 'error'
  if (evt.kind === 'message') console.log('WS message:', evt);
  if (evt.kind === 'close') off();
});

await window.zilt.ws.send(id, 'hello websocket');
await window.zilt.ws.close(id, 1000, 'bye');
```

`connect` initiates the connection and resolves with its numeric `id`; handshake and message events arrive asynchronously through `ws.on(id, cb)`. `wss://` uses the native TLS/proxy stack.

## 6. Native Dialogs (`window.zilt.dialog`)

Call system native dialogs straight from JS (modal, semantics aligned with Tauri):

```js
// Open file: returns path string, or null if cancelled
const path = await window.zilt.dialog.openFile({
  title: 'Pick an image',
  filters: [{ name: 'Images', pattern: '*.png;*.jpg' }], // fields are `name` and `pattern`
});

const files = await window.zilt.dialog.pickFiles({ title: 'Select files' });

// Save dialog: use snake_case `default_name` (opts are passed straight to Zig without camelCase mapping!)
const saveTo = await window.zilt.dialog.saveFile({ title: 'Export', default_name: 'export.json' });

const dir = await window.zilt.dialog.pickFolder({ title: 'Pick folder' });

// Message box: returns 'ok' | 'cancel' | 'yes' | 'no'
const answer = await window.zilt.dialog.messageBox({
  caption: 'Delete item',
  text: 'This cannot be undone. Continue?',
  kind: 'warning',        // 'info' | 'warning' | 'error' | 'question'
  buttons: 'yes_no',      // 'ok' | 'ok_cancel' | 'yes_no'
});
if (answer === 'yes') { /* delete */ }
```

Zig `Context` also offers `pickColor` and `pickFont` for backend-side dialogs — see [Commands & IPC](/de/guide/commands-ipc).

## 7. Subprocesses, System Info & Desktop Integration

### Subprocesses (`process`)

```js
// spawn({ id, argv, path }): pass your own unique positive `id` (defaults to 0 if omitted — don't share 0 across processes!)
// The process working directory field in the builtin handler is named `path`.
await window.zilt.process.spawn({
  id: 1001,
  argv: ['git', 'status', '--short'],
  path: '/home/me/my-repo', // Optional working directory
});

const offProc = window.zilt.process.on(1001, (evt) => {
  // stdout/stderr/exit events arrive via processEvent for this id; log `evt` to inspect exact fields
  console.log('process event:', evt);
});

const running = await window.zilt.process.list();
await window.zilt.process.kill(1001, 1);
```

Spawning requires a `"shell:<program>"` scope rule (e.g. `"shell:git"`) in `scopes` or runtime grant. For bundling external binaries (`external_bin` sidecars), see [Getting Started](/de/guide/getting-started).

### System info, autostart, appearance, taskbar, notifications

```js
// System info
const all = await window.zilt.system.info('all'); // also 'os' / 'monitors', or os() / monitors()
const osInfo = await window.zilt.system.os();
const monitors = await window.zilt.system.monitors();
const cursor = await window.zilt.system.cursorPosition(); // Global screen cursor coords
// Relaunch with admin elevation: window.zilt.system.adminRestart(['--flag'])

// Launch at login (`query` returns { enabled, command })
const st = await window.zilt.autostart.query();
await window.zilt.autostart.enable(['--minimized']); // Optional extra CLI args
await window.zilt.autostart.disable();
await window.zilt.autostart.toggle();

// Window appearance (e.g. corner preference)
await window.zilt.appearance.apply({ cornerPreference: 'round' });

// Taskbar progress & badges
await window.zilt.taskbar.progress(45, 'normal');
await window.zilt.taskbar.clearProgress();
await window.zilt.taskbar.badgeCount(3);          // Numeric badge; 0 clears
await window.zilt.taskbar.flash(3);              // Flash taskbar icon

// Notifications
await window.zilt.notification.show({ title: 'Build finished', body: 'Took 12s' });
const permStatus = await window.zilt.notification.status();

// Scheduled notification: uses an in-process timer (fires only while the app is running!)
await window.zilt.notification.schedule({ tag: 'remind-1', title: 'Break', body: 'Stretch', delay_ms: 60000 });

// Open URLs/paths with OS defaults (or use window.zilt.opener.*)
await window.zilt.shell.openUrl('https://github.com/WindChenhy/zilt');
await window.zilt.opener.reveal('/home/me/report.pdf');

// Path helpers: all return Promises!
const joined = await window.zilt.path.join('a', 'b', 'c.txt');
const base = await window.zilt.path.basename(joined);
const dir = await window.zilt.path.dirname(joined);
const ext = await window.zilt.path.extname('a.txt');
const norm = await window.zilt.path.normalize(joined);
```
