---
i18nFallback: true
---

# Testing, Logging & Debugging

::: info Übersetzung ausstehend
Diese Seite wurde noch nicht ins Deutsche übersetzt: **Der folgende Text ist das englische Original**. Du kannst die Übersetzung direkt über den Button „Diese Seite auf GitHub bearbeiten“ unten auf der Seite unterstützen. Entferne nach der Übersetzung diesen Hinweis sowie `i18nFallback: true` aus dem Frontmatter.
:::

Build a repeatable test-and-troubleshoot loop for Zilt apps with `zig test`, Vitest, `zilt shot`, DevTools and `zilt.log`.

This guide corresponds to Wails 3's Debugging / Testing / End-to-End Testing / Panic Handling guides, mapped onto Zilt's Zig + system WebView toolchain.

## 1. Test pyramid

| Layer | What it covers | Tool | Needs a display? |
|---|---|---|---|
| Pure logic unit tests | Word counts, parsing, validation, pagination | `zig test` (Zig std tests) | No |
| Framework/tooling regression | When you modified vendored `src/zilt/`, `build.zig` or `templates/` | `zig build test` | No |
| Frontend unit tests | Pure utilities, reducers, binding call arguments | Vitest + mocked bindings / `window.zilt` | No |
| End-to-end smoke | App starts, first paint renders, real IPC roundtrip | `zilt shot`, self-exit test mode, `zilt mcp` | Yes (`xvfb-run` on Linux CI) |

Rule of thumb: **push anything that can run outside the WebView into a `zig test`-able pure Zig module or pure JS/TS function**, and keep command handlers and UI as thin adapters. Most regressions then never need a window.

## 2. Backend unit tests (`zig test`)

Don't pile business logic into `src/commands.zig` — move pure functions into their own file and keep the command as a thin adapter. For example, extract the word counter from the [Notes App tutorial](/de/guide/tutorial-notes) into `src/note_stats.zig`:

```zig
const std = @import("std");

pub const Stats = struct { chars: u32, words: u32 };

/// Counts non-whitespace characters and words (CJK wide chars count as one word each).
pub fn count(text: []const u8) Stats {
    var chars: u32 = 0;
    var words: u32 = 0;
    var in_word = false;
    var it = std.unicode.Utf8View.initUnchecked(text).iterator();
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
            words += 1;
            in_word = false;
        }
    }
    return .{ .chars = chars, .words = words };
}

test "count: mixed CJK and ASCII" {
    const s = count("hello 世界");
    try std.testing.expectEqual(@as(u32, 7), s.chars);
    try std.testing.expectEqual(@as(u32, 3), s.words); // hello + 世 + 界
}

test "count: empty and whitespace only" {
    const s = count("  \n\t ");
    try std.testing.expectEqual(@as(u32, 0), s.chars);
    try std.testing.expectEqual(@as(u32, 0), s.words);
}
```

```sh
zig test src/note_stats.zig
```

Then call it from `src/commands.zig`:

```zig
const note_stats = @import("note_stats.zig");

pub fn noteStats(_: Context, args: struct { content: []const u8 }) !struct { chars: u32, words: u32 } {
    const s = note_stats.count(args.content);
    return .{ .chars = s.chars, .words = s.words };
}
```

- `zig test <file>` compiles just that file and its imports — no display needed, millisecond feedback;
- Using `std.testing.allocator` automatically reports memory leaks at the end of the test;
- Error paths are testable too: `try std.testing.expectError(error.OutOfRange, parsePage(0));`;
- `zig build test` in a generated project runs the **vendored framework + tooling test suites** (`src/zilt/` and `src/tools/tests.zig`); use it after editing framework sources or the `build.zig` template, not as your daily app unit test.

### Command errors vs panics

- Model expected failures in `commands.zig` with Zig error unions (`!Return`, e.g. `error.NotFound`, `error.TooLarge`) instead of `unreachable` / `@panic` on user input;
- Errors are serialized back to the frontend; typed bindings throw `ZiltCommandError` with `e.code` equal to the error name (see [Commands & IPC](/de/guide/commands-ipc)). Catch them in the UI and show recoverable feedback;
- A real panic kills the process — reserve it for programming bugs, never for I/O, parsing or permission failures.

## 3. Frontend unit tests (Vitest)

Install Vitest in a Vite template's `frontend/` and add a `test` script:

```sh
cd frontend
npm i -D vitest
```

```json
{
  "scripts": {
    "dev": "vite",
    "build": "vite build",
    "test": "vitest run"
  }
}
```

**Test pure functions** (extract filtering/formatting into `src/lib/`):

```ts
// frontend/src/lib/todo.ts
export type Todo = { id: number; text: string; done: boolean };
export type Filter = 'all' | 'active' | 'done';

export function filterTodos(todos: Todo[], filter: Filter): Todo[] {
  if (filter === 'active') return todos.filter((t) => !t.done);
  if (filter === 'done') return todos.filter((t) => t.done);
  return todos;
}
```

```ts
// frontend/src/lib/todo.test.ts
import { describe, expect, it } from 'vitest';
import { filterTodos, type Todo } from './todo';

const sample: Todo[] = [
  { id: 1, text: 'Write docs', done: false },
  { id: 2, text: 'Ship release', done: true },
];

describe('filterTodos', () => {
  it('filters by status', () => {
    expect(filterTodos(sample, 'all')).toHaveLength(2);
    expect(filterTodos(sample, 'active').map((t) => t.id)).toEqual([1]);
    expect(filterTodos(sample, 'done').map((t) => t.id)).toEqual([2]);
  });
});
```

**Mock generated bindings and `window.zilt`**:

```ts
// frontend/src/lib/summary.test.ts
import { beforeEach, describe, expect, it, vi } from 'vitest';

// Option 1: mock the bindings module generated by zig build gen
vi.mock('../../bindings/zilt', () => ({
  todoSummary: vi.fn().mockResolvedValue({ text: '2 total · 1 pending · 1 done' }),
  notifyMe: vi.fn().mockResolvedValue(undefined),
}));

// Option 2: mock built-ins (code calling window.zilt.store directly)
const store = { get: vi.fn(), set: vi.fn() };
beforeEach(() => {
  store.get.mockReset().mockResolvedValue('[]');
  store.set.mockReset().mockResolvedValue(undefined);
  vi.stubGlobal('window', { zilt: { store, dialog: { messageBox: vi.fn() } } });
});

import { todoSummary } from '../../bindings/zilt';

describe('todo summary binding', () => {
  it('returns backend summary text', async () => {
    const res = await todoSummary(2, 1);
    expect(res.text).toContain('1 pending');
  });
});
```

```sh
cd frontend && npm test
```

## 4. Runtime debugging toolbox

| Scenario | Tool |
|---|---|
| Layout / styles / network / performance | `await window.zilt.webview.devtools()` opens the WebView DevTools (Windows WebView2 / macOS WKWebView dev menu / Linux WebKitGTK Inspector); Windows also has `window.zilt.webview.cdp` and `captureScreenshot` (see [Windows & WebViews](/de/guide/windows-webviews)) |
| Unified log output | Frontend `window.zilt.log('info', 'user clicked export')`; backend `zilt.log.print("[tag] {s}", .{msg})` |
| Log file | `zilt.log` in the app working directory (the project root during development; `zig build dev` writes there too) |
| Evaluate JS in the live page | `await window.zilt.eval('document.title')` |
| In-page element inspector | `window.zilt.inspector.*` (`open / close / active / report / inspect / pick`, see [API & Config Cheatsheet](/de/guide/api-cheatsheet)) |
| Environment & dependency check | `zilt doctor` / `zilt doctor --json` (or `zig build doctor` in the framework repo) |
| Project config summary | `zilt info` |
| First-paint screenshot | `zilt shot` (next section) |

Suggested order: `zilt doctor` for environment issues → read `zilt.log` (`[webview]` / `[ipc]` / `[frontend]` prefixes) to locate the stage → open DevTools or `eval` for in-page state → map `PermissionDenied` / `PermissionNotGranted` against [Security & ACL](/de/guide/security-acl).

## 5. End-to-end: screenshot smoke & self-exit tests

### 5.1 `zilt shot` screenshot smoke

```sh
zig build
zilt shot ./zig-out/bin/app -o shot.png --settle 800 --timeout 15000
```

- `-o/--out` output file (default `zilt-shot.png`);
- `--settle` ms to wait after navigation completes before capturing (default 500); `--timeout` total app + capture timeout (1000..600000, default 20000), and must satisfy `settle + 1000 <= timeout`;
- Implemented on all three desktop platforms (Windows / macOS / Linux); wrap with `xvfb-run -a zilt shot ...` on headless Linux CI.

Use it in CI to assert the app launches, doesn't crash, renders the first screen and emits a non-empty PNG.

### 5.2 Real IPC without a physical machine: self-exit mode

To automate the **real IPC roundtrip**, let the page exit the app after making its assertions, then judge pass/fail by exit code and logs. The framework repo's template dev E2E (`scripts/test-template-dev.mjs`) uses exactly this pattern:

1. Scaffold a temporary project with `zilt new`; the dev server behind `zig build dev` serves a test page;
2. The test page exists only on the dev server (not in embedded assets) — if the app fails to load the dev URL, it will never exit on its own;
3. The page runs `await window.zilt.invoke('greet', { name: 'e2e' })` → `window.zilt.emit('frontendLog', { msg: 'dev-e2e-ok ...' })` → after 600ms `await window.zilt.invoke('exitApp', {})`;
4. Once the process exits, assert `zilt.log` contains `dev-e2e-ok`, the dev server received requests, and the exit code is 0.

You can apply the same trick to your app: add a test-build-only command (or call `exitApp` only from a dev page) and check logs + exit code in CI.

### 5.3 CI example

```yaml
name: ci
on: [push, pull_request]
jobs:
  test:
    strategy:
      matrix:
        os: [ubuntu-latest, windows-latest, macos-latest]
    runs-on: ${{ matrix.os }}
    steps:
      - uses: actions/checkout@v4
      - uses: mlugg/setup-zig@v2
        with:
          version: 0.17.1
      - name: Pure logic tests
        run: zig test src/note_stats.zig
      - name: Build app
        run: zig build
      - name: Frontend tests
        if: hashFiles('frontend/package.json') != ''
        run: cd frontend && npm ci && npm test
```

> Native-window smoke (`zilt shot` or self-exit) cannot run in a plain browser — it needs a real WebView; prefix with `xvfb-run -a` on Linux runners. Keep unit-test jobs separate from native smoke jobs so failures are easier to pinpoint.

### 5.4 Drive a real app with MCP and AI agents

`zilt mcp` exposes page, command and screenshot abilities over stdio for Claude Desktop, Cursor and other MCP clients — great for exploratory verification and automation. Protocol details and client setup are in [Mobile, MCP & Debugging §2](/de/guide/mobile-mcp-agent).

## 6. Best practices

**✅ Do**

- Write a failing, reproducible test first (Zig pure logic or Vitest), then fix the bug;
- Keep command handlers thin and business rules in standalone files;
- Mock the bindings module (`vi.mock('../bindings/zilt')`) instead of spinning up the backend in unit tests;
- Test error paths (`ZiltCommandError.code`) and boundary inputs (empty strings, oversized pages, invalid JSON);
- Cover native smoke on all three platforms in CI and keep logs/screenshots on failure.

**❌ Don't**

- Don't use `panic` / `unreachable` for business errors in commands;
- Don't assert on DOM after a fixed `sleep` — wait on events/polling/self-exit signals;
- Don't treat the full vendored `zig build test` as your app unit test (slow and unrelated to your change);
- Don't skip failing tests or commit flaky timing-sensitive assertions;
- Don't open `frontend/index.html` directly in a browser as "end-to-end" — it has no `window.zilt` runtime.

## 7. Checklist

- [ ] Pure logic lives in standalone files with `zig test` cases, including error/boundary paths
- [ ] Frontend pure functions and mocked bindings have Vitest cases
- [ ] `zilt doctor` is green locally and in CI
- [ ] Log levels and tag prefixes are clear (`[tag]` / `[webview]` / `[ipc]`)
- [ ] CI runs native smoke on all three platforms (`zilt shot` or self-exit) and keeps logs/screenshots on failure
- [ ] All commands/events are re-tested after tightening the ACL whitelist

## 8. Next steps

- Troubleshoot permission denials: [Security & ACL](/de/guide/security-acl)
- Make your app faster and leaner: [Performance](/de/guide/performance)
- Automate your app with MCP and agents: [Mobile, MCP & Debugging](/de/guide/mobile-mcp-agent)
- Look up APIs and events: [API & Config Cheatsheet](/de/guide/api-cheatsheet) · Back to [Tutorials Overview](/de/guide/tutorials)

