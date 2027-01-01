---
i18nFallback: true
---

# Integration Patterns: SQLite, HTTP, Sidecar & Plugins

::: info Übersetzung ausstehend
Diese Seite wurde noch nicht ins Deutsche übersetzt: **Der folgende Text ist das englische Original**. Du kannst die Übersetzung direkt über den Button „Diese Seite auf GitHub bearbeiten“ unten auf der Seite unterstützen. Entferne nach der Übersetzung diesen Hinweis sowie `i18nFallback: true` aus dem Frontmatter.
:::

Connect Zilt apps to local data, remote services, external binaries and pluggable extensions with four proven patterns.

This guide maps Wails 3's "Integration patterns: database / REST API" (plus sidecar vs plugin selection) onto Zilt's built-in `sql` / `http` / `process` APIs and plugin system.

## 1. Choosing an integration approach

| Need | Recommended approach | Zilt capability | Permission requirement |
|---|---|---|---|
| Local structured data (lists, search, relations) | Built-in SQLite | `window.zilt.sql` (switchable to MySQL / PostgreSQL) | `__zilt.sql` or the template's `"*"` |
| Call a remote HTTP/JSON API | Native HTTP client | `window.zilt.http.request / stream / upload` | `http:` rules in capability `scopes` |
| Call a local CLI / bundled sidecar binary | Child process | `external_bin` in `project.zig` + `window.zilt.process` | `shell:<program>` in `scopes` |
| Third-party extensions, isolation, separately shipped capabilities | Plugins (separate process) | `Config.plugins` + `window.zilt.plugins` | Plugin permission policy (see [Plugins](/de/guide/plugins)) |

Keep simple CRUD in `src/commands.zig` (same process, no extra lifecycle boundary); reach for plugins when you need isolated lifecycle, permission isolation or third-party distribution.

## 2. Local data: SQLite repository pattern

Centralize schema and queries in one frontend module; components only call repository functions. Example for notes:

```ts
// frontend/src/lib/notesRepo.ts
export type NoteRow = {
  id: number;
  title: string;
  body: string;
  updated_at: number;
};

const DB = 'notes.db'; // SQLite database file

export async function initNotesDb(): Promise<void> {
  // Versioned migration: runs only when the version increases; sets PRAGMA user_version on success
  await window.zilt.sql.migrate(DB, 1, [
    `CREATE TABLE IF NOT EXISTS notes (
       id INTEGER PRIMARY KEY AUTOINCREMENT,
       title TEXT NOT NULL,
       body TEXT NOT NULL DEFAULT '',
       updated_at INTEGER NOT NULL,
       synced_at INTEGER,
       remote_id TEXT
     )`,
    `CREATE INDEX IF NOT EXISTS idx_notes_updated ON notes(updated_at DESC)`,
  ]);
}

export async function listNotes(limit = 50, offset = 0): Promise<NoteRow[]> {
  return (await window.zilt.sql.query(
    DB,
    'SELECT id, title, body, updated_at FROM notes ORDER BY updated_at DESC LIMIT ? OFFSET ?',
    [limit, offset],
  )) as NoteRow[];
}

export async function searchNotes(keyword: string, limit = 50): Promise<NoteRow[]> {
  return (await window.zilt.sql.query(
    DB,
    'SELECT id, title, body, updated_at FROM notes WHERE title LIKE ? OR body LIKE ? ORDER BY updated_at DESC LIMIT ?',
    [`%${keyword}%`, `%${keyword}%`, limit],
  )) as NoteRow[];
}

export async function insertNote(title: string, body: string): Promise<number> {
  const res = await window.zilt.sql.execute(
    DB,
    'INSERT INTO notes (title, body, updated_at) VALUES (?, ?, ?)',
    [title, body, Date.now()],
  );
  return res.last_id;
}

export async function updateNote(id: number, title: string, body: string): Promise<void> {
  await window.zilt.sql.execute(DB, 'UPDATE notes SET title = ?, body = ?, updated_at = ? WHERE id = ?', [
    title,
    body,
    Date.now(),
    id,
  ]);
}

export async function deleteNote(id: number): Promise<void> {
  await window.zilt.sql.execute(DB, 'DELETE FROM notes WHERE id = ?', [id]);
}
```

Key points:

- **Migrations are append-only**: bump `version` and add statements for new columns/indexes; never edit already-shipped migrations;
- **Parameterized queries** (`?` + params) prevent SQL injection; don't concatenate SQL strings. Type mapping follows [Data, Storage, Files & Network §3](/de/guide/data-storage-network) (number / string / null);
- **Select only needed columns + LIMIT/OFFSET pagination**, backed by an index on `updated_at DESC`;
- To switch to a remote database, change the first argument to a DSN and pass `'mysql'` / `'postgresql'` as the 4th — repository signatures stay unchanged;
- For storage locations and scope semantics see [Data, Storage, Files & Network](/de/guide/data-storage-network); keep large binaries out of SQLite BLOBs (use `fs` or object storage).

## 3. Remote APIs: HTTP client pattern

Zilt's `window.zilt.http` sends requests from the Zig backend — free of browser CORS, with timeouts, proxy support and streaming.

### 3.1 Wrap an API client with timeouts and error mapping

```ts
// frontend/src/lib/api.ts
export class ApiError extends Error {
  constructor(
    public status: number,
    message: string,
  ) {
    super(message);
  }
}

export async function apiFetch<T>(path: string, init: RequestInit = {}): Promise<T> {
  let res;
  try {
    res = await window.zilt.http.request({
      url: `https://api.example.com${path}`,
      method: init.method ?? 'GET',
      headers: {
        'Content-Type': 'application/json',
        Accept: 'application/json',
        ...(init.headers as Record<string, string> | undefined),
      },
      body: typeof init.body === 'string' ? init.body : undefined,
      timeout_ms: 15000,
      followRedirects: true,
    });
  } catch (e) {
    // Timeouts, DNS, connection failures, ACL denials land here
    throw new ApiError(0, `network error: ${String(e)}`);
  }
  if (res.status < 200 || res.status >= 300) {
    throw new ApiError(res.status, res.body.slice(0, 300));
  }
  return (res.body ? JSON.parse(res.body) : undefined) as T;
}

export async function getItems(): Promise<{ id: number; name: string }[]> {
  return apiFetch('/items');
}
```

### 3.2 Retry with backoff (idempotent requests only)

```ts
export async function retry<T>(fn: () => Promise<T>, times = 3): Promise<T> {
  let lastErr: unknown;
  for (let i = 0; i < times; i++) {
    try {
      return await fn();
    } catch (e) {
      lastErr = e;
      const status = e instanceof ApiError ? e.status : 0;
      const retryable = status === 0 || status === 429 || status >= 500;
      if (!retryable || i === times - 1) break;
      await new Promise((r) => setTimeout(r, 300 * 2 ** i)); // 300ms → 600ms → …
    }
  }
  throw lastErr;
}
```

### 3.3 Large files & security

- Large downloads: `window.zilt.http.stream(opts, onChunk)` for chunked progress; multipart: `http.upload`; resumable uploads: `http.uploadResumable` (takes an absolute local path, validated by fs scope);
- ACL: declare explicit `"http:https://api.example.com/*"` rules in the capability `scopes` in `app_config.zig`; unmatched URLs are denied after tightening (see [Security & ACL](/de/guide/security-acl));
- **Never** enable `insecureTls: true` in production (local self-signed testing only);
- Don't hardcode tokens/credentials in frontend code that ships embedded in `frontend/dist` — collect them in a settings page and store via `window.zilt.store`, or read protected external config from a same-process Zig command.

## 4. External tools: sidecars & child processes

When you need a local CLI (`git`, `ffmpeg`) or a bundled helper executable:

```ts
// 1) Spawn with a unique id; argv[0] is the program, path is the working directory
await window.zilt.process.spawn({
  id: 1001,
  argv: ['git', 'status', '--short'],
  path: 'C:/work/my-repo',
});

// 2) Subscribe to stdout / stderr / exit events for that id
const off = window.zilt.process.on(1001, (evt) => {
  console.log('process event:', evt);
});

// 3) List or terminate when needed
const running = await window.zilt.process.list();
await window.zilt.process.kill(1001, 1);
off();
```

Pitfalls and rules:

- Always pass a unique positive integer `id` (don't rely on default `0`, or events cross-talk); `off()` and terminate processes on page unload so no orphans are left;
- Permissions: declare `"shell:git"` (or the exact executable name) in capability `scopes`;
- Bundling sidecars: put them under `bin/<name>-<triple>` and list them in `external_bin` in `src/project.zig` so packaging ships them (see `external_bin` in [Getting Started](/de/guide/getting-started));
- For rich bidirectional protocols (many JSON-RPC frames, isolated crash domains), build a **Zilt plugin** instead of hand-rolling raw process stream parsing. See [Plugins](/de/guide/plugins) for the manifest, permission policy and frontend API.

## 5. Combined pattern: local-first + background sync

A typical business flow: local SQLite writes respond instantly; when the network is available, sync to a remote API.

```ts
// frontend/src/lib/sync.ts
import { apiFetch } from './api';

type PendingNote = { id: number; title: string; body: string };

export async function syncNotes(): Promise<{ pushed: number; failed: number }> {
  const pending = (await window.zilt.sql.query(
    'notes.db',
    'SELECT id, title, body FROM notes WHERE synced_at IS NULL ORDER BY id LIMIT 100',
  )) as PendingNote[];

  let pushed = 0;
  let failed = 0;
  for (const note of pending) {
    try {
      const remote = await apiFetch<{ id: string }>('/notes', {
        method: 'POST',
        body: JSON.stringify({ title: note.title, body: note.body }),
      });
      await window.zilt.sql.execute(
        'notes.db',
        'UPDATE notes SET synced_at = ?, remote_id = ? WHERE id = ?',
        [Date.now(), remote.id, note.id],
      );
      pushed += 1;
    } catch {
      failed += 1; // leave synced_at NULL so the next run retries
    }
  }
  return { pushed, failed };
}
```

- Local writes never wait on the network; sync failures only mark rows pending and never block the UI;
- Batch sync takes `LIMIT 100` at a time to avoid long transactions and memory spikes;
- Report progress via channels/events (see [Performance](/de/guide/performance) and [Commands & IPC](/de/guide/commands-ipc));
- Define the conflict policy explicitly (last-write-wins vs version/updated_at comparison) — don't silently overwrite.

## 6. Best practices & checklist

**✅ Do**

- Use parameterized SQL + pagination + column projection; version schema changes with `migrate`;
- Centralize HTTP: timeouts, status mapping, retries with backoff for idempotent calls, readable user errors;
- Keep ACL whitelists minimal: `http:` scoped to exact domains, `shell:` to exact program names;
- Use unique process ids, always listen and clean up; model complex extensions as plugins;
- Design offline/sync failures, retries and conflict rules explicitly; batch with pagination.

**❌ Don't**

- Don't concatenate SQL strings or ship `insecureTls: true`;
- Don't hardcode API tokens/keys into frontend code embedded in the bundle;
- Don't return entire tables or whole process outputs from one `invoke`;
- Don't rely on default `process.spawn` ids and don't forget `off()` / `kill()`;
- Don't let network failures block core local features.

**Checklist**

- [ ] Schema/indexes have versioned migrations; queries are paginated and parameterized
- [ ] Remote API has unified timeout, error mapping and retry strategy
- [ ] Capability `scopes` declares explicit `http:` / `shell:` rules and passes after tightening ACL
- [ ] Child processes use unique ids, unbind events and handle abnormal exits; sidecars declared in `external_bin`
- [ ] Offline/sync failure paths recover; conflict policy documented
- [ ] Secrets never reach the frontend build output

## 7. Next steps

- SQLite / files / HTTP / child process API details: [Data, Storage, Files & Network](/de/guide/data-storage-network)
- Plugin manifests and permissions: [Plugins](/de/guide/plugins)
- Tightening and troubleshooting permissions: [Security & ACL](/de/guide/security-acl)
- Performance and bandwidth: [Performance](/de/guide/performance) · Back to [Tutorials Overview](/de/guide/tutorials)

