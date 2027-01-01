---
i18nFallback: true
---

# Performance

::: info Übersetzung ausstehend
Diese Seite wurde noch nicht ins Deutsche übersetzt: **Der folgende Text ist das englische Original**. Du kannst die Übersetzung direkt über den Button „Diese Seite auf GitHub bearbeiten“ unten auf der Seite unterstützen. Entferne nach der Übersetzung diesen Hinweis sowie `i18nFallback: true` aus dem Frontmatter.
:::

Make Zilt apps start faster, speak lighter IPC, use steadier memory and ship smaller installers.

This guide follows the structure of Wails 3's Performance guide (frontend / backend / memory / events / build / profiling); every example maps to Zilt's `window.zilt` built-ins and Zig command model.

## 1. Frontend optimization

### Bundle size

Frontend output is embedded directly into the binary (`zig build frontend` → `frontend/dist`): **every extra 1 MB in `frontend/dist` is roughly 1 MB in the installer**. Check size before shipping:

```sh
cd frontend && npm run build
du -sh dist        # Windows: Get-ChildItem dist -Recurse | Measure-Object Length -Sum
```

What you can trim in Vite templates (React / Vue / Svelte / Solid / Preact / Angular):

```ts
// frontend/vite.config.ts (templates already include their framework plugin; merge as needed)
import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';

export default defineConfig({
  plugins: [react()],
  build: {
    target: 'es2022',
    sourcemap: false, // no source maps needed in production
    rollupOptions: {
      output: {
        manualChunks: {
          vendor: ['react', 'react-dom'], // split framework code for caching and smaller deltas
        },
      },
    },
  },
  esbuild: {
    drop: ['console', 'debugger'], // strip debug output (to keep errors use pure: ['console.log'])
  },
});
```

### Code splitting and lazy loading

Load only what the first screen needs; lazy-load settings pages, charts, editors:

```tsx
import { lazy, Suspense } from 'react';

const Settings = lazy(() => import('./Settings'));

export function Shell() {
  return (
    <Suspense fallback={<p>Loading settings…</p>}>
      <Settings />
    </Suspense>
  );
}
```

### Static assets

- Prefer WebP / SVG for images and compress them before build; anything in `frontend/public/` is copied verbatim into `dist` and embedded — don't drop multi-MB raw assets there;
- Don't inline big files as base64 inside JS/CSS; for large local files use `window.zilt.fs.readStream` chunks or `window.zilt.http.uploadResumable`;
- Ship only the font weights/subsets you use; avoid bundling whole CJK font families.

## 2. Backend commands & IPC

Page ↔ Zig communication goes through the WebView IPC (JSON serialization): **each `invoke` costs roughly proportional to the size of its arguments and response**.

### Paginate and project — never return everything at once

```ts
// ❌ Bad: pull every note to the frontend
const all = await window.zilt.invoke('listNotes', {});

// ✅ Good: paginate and select only needed columns (SQLite example, schema in Data guide §3)
const page = 1;
const size = 50;
const rows = await window.zilt.sql.query(
  'app.db',
  'SELECT id, title, updated_at FROM notes ORDER BY updated_at DESC LIMIT ? OFFSET ?',
  [size, (page - 1) * size],
);
```

Same for Zig commands: accept `limit` / `offset` / `cursor`, return `{ items, next_cursor, total }` instead of whole tables or log files.

### Split long tasks and stream progress

A synchronous command blocks its promise until it returns, making the UI feel stuck. Split long work into "start command + channel progress":

```js
// Frontend: create a backpressured channel and pass its id to Zig
const ch = window.zilt.channel.create({
  maxInFlight: 16,
  onmessage: (data, seq) => renderProgress(data),
  onclose: (err) => { if (err) showError(err); },
});
await window.zilt.invoke('exportAll', { channel_id: ch.id });
```

```zig
// Zig: push progress/results in chunks, close the channel at the end (full API in Commands & IPC §4)
pub fn exportAll(ctx: Context, args: struct { channel_id: u32 }) !void {
    // Illustrative: total_chunks / buildChunk come from your business logic
    var seq: u32 = 0;
    while (seq < total_chunks) : (seq += 1) {
        const payload = try buildChunk(ctx.allocator, seq);
        ctx.channelSendText(args.channel_id, seq, payload);
    }
    ctx.channelClose(args.channel_id, null);
}
```

- Use `ctx.channelSendBinary` / binary channel frames or `ctx.postBinary` for binary payloads — avoid JSON/base64 bloat;
- Both directions support `maxInFlight` backpressure (`window.zilt.channel.create({ maxInFlight })` + `ctx.channelCredit(id, n)`), so a slow consumer can't blow up memory;
- Downstream frames carry an FNV-1a32 checksum; mismatches trigger `onclose('checksum')`.

### Cache expensive results

- Cache read-only configs, parsed templates and indexes; invalidate on change (mtime or version);
- Don't use unbounded module-level globals as a "cache" — they live for the whole process (see memory below);
- Coalesce identical concurrent requests on the frontend (reuse an in-flight promise).

## 3. Memory optimization

- **Allocate dynamic strings returned to the frontend with `ctx.allocator`** — never return stack buffers or leak raw `malloc` pointers;
- Free manually allocated memory in long-lived tasks/plugins/background state; run that logic under `std.testing.allocator` so tests report leaks automatically;
- Module-level containers (`ArrayList` / `HashMap` / caches) must have a bound or cleanup policy so long-running sessions don't grow forever;
- Frontend: `URL.revokeObjectURL` after use; `close()` channels and unbind `window.zilt.on` listeners on unload/component unmount to avoid callback pile-up;
- Render large lists (logs, tables) as a visible window (virtual list) instead of attaching 100k DOM nodes.

## 4. Event & stream optimization

- **Debounce/throttle high-frequency inputs**: don't `invoke` on every keystroke/scroll/resize — debounce (after typing stops) or throttle (once per window):

```js
let timer;
input.addEventListener('input', (e) => {
  clearTimeout(timer);
  timer = setTimeout(() => {
    window.zilt.invoke('noteStats', { content: e.target.value });
  }, 120); // e.g. stats debounce in the Notes tutorial
});
```

- **Batch updates**: combine multiple `emit` frames into one array (`ctx.emit('progress', .{ .items = batch })`) to cut IPC trips and re-renders;
- **Prefer events over polling**: push state changes with `ctx.emit` / channels instead of `setInterval` + `invoke`;
- **Subscribe only when needed**: unsubscribe `window.zilt.on('event', cb)` when done; target specific windows with `ctx.emitTo`;
- Upload/download progress is throttled by design: `http.upload` reports near-10Hz real progress on Windows, while Linux (libsoup3) only emits coarse 0/total frames — design indeterminate progress fallbacks (see [Data, Storage, Files & Network §4](/de/guide/data-storage-network)).

## 5. Build & runtime optimization

- `zig build run` defaults to **Debug** (fast compiles, full debug checks, slower runtime); benchmark with Release:

```sh
zig build -Doptimize=ReleaseFast run
zig build -Doptimize=ReleaseSafe run
```

- Distribution builds (`rel_app` used by `zig build bundle` / `pack`) are pinned to `.ReleaseSafe` in the template `build.zig`: safety checks stay enabled while performance is close to ReleaseFast — a solid default for desktop shipping;
- If size matters most, switch `rel_app_mod`'s `.optimize = .ReleaseSafe` to `.ReleaseSmall` (trades speed; re-test everything and re-benchmark);
- Reduce embedded assets: `frontend/dist` size directly drives binary size; keep unneeded files out of `frontend/public/` and `frontend.dist`;
- Package external binaries (sidecars) under `bin/<name>-<triple>` and declare them via `external_bin` instead of embedding them.

## 6. Profiling

Measure first, then optimize:

| Layer | Tool |
|---|---|
| Frontend rendering / JS / memory snapshots | `await window.zilt.webview.devtools()` → DevTools Performance / Memory panels; on Windows, script collection via `window.zilt.webview.cdp` |
| In-page element/layout inspection | `window.zilt.inspector.*` |
| Zig backend | Reproduce with `zig build -Doptimize=ReleaseFast`; run logic under `std.testing.allocator` for leak checks; Visual Studio / WPR (ETW) on Windows, Instruments (Time Profiler / Allocations) on macOS, `perf` / `valgrind --tool=massif` on Linux |
| IPC roundtrips & payload size | Temporary logs at command/event boundaries (`zilt.log.print`) or `window.zilt.log` counters to measure frequency and sizes |
| Bundle size | Compare `frontend/dist` total and `zig build bundle`/`pack` artifacts before vs after |

## 7. Best practices

**✅ Do**

- Quantify the bottleneck first (DevTools / timing logs / artifact sizes), then optimize;
- Paginate large result sets, select only needed columns, stream large files;
- Debounce/throttle high-frequency events, batch updates, prefer events over polling;
- Bound module-level caches and leak-test with `std.testing.allocator`;
- Trim frontend dependencies/assets and check `frontend/dist` size before shipping;
- Benchmark and ship Release builds; keep Debug for everyday development.

**❌ Don't**

- Don't return whole tables / files / logs through `invoke`;
- Don't block a synchronous command for seconds before returning (split into chunks/progress via channels);
- Don't poll backend state with `setInterval`;
- Don't disable security checks for "speed" (`insecureTls` is only for local self-signed testing, never production);
- Don't draw performance conclusions from `zig build run` (Debug);
- Don't let module-level global containers grow without bound.

## 8. Performance checklist

- [ ] `frontend/dist` size checked; unused deps, large images and full font families removed
- [ ] Non-critical first-screen modules lazy-loaded
- [ ] List/query commands paginated; SQL selects only needed columns
- [ ] Long tasks stream chunks via channels with `maxInFlight` backpressure
- [ ] High-frequency inputs/scroll/events debounced or throttled; batches merged
- [ ] Module-level containers bounded/cleaned; tests leak-free
- [ ] Critical paths re-measured on a Release build
- [ ] Gains verified with DevTools / OS profiler

## 9. Next steps

- Full command, event, channel and WML API: [Commands & IPC](/de/guide/commands-ipc)
- File/network/database interfaces: [Data, Storage, Files & Network](/de/guide/data-storage-network)
- Debugging and logging: [Testing, Logging & Debugging](/de/guide/testing-debugging)
- Packaging and updates: [Packaging, Signing & Auto-Update](/de/guide/packaging-updates) · Back to [Tutorials Overview](/de/guide/tutorials)

