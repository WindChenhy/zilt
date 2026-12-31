---
i18nFallback: true
---

# FAQ & Troubleshooting

::: info Übersetzung ausstehend
Diese Seite wurde noch nicht ins Deutsche übersetzt: **Der folgende Text ist das englische Original**. Du kannst die Übersetzung direkt über den Button „Diese Seite auf GitHub bearbeiten“ unten auf der Seite unterstützen. Entferne nach der Übersetzung diesen Hinweis sowie `i18nFallback: true` aus dem Frontmatter.
:::

When something breaks, do two things first: **run `zilt doctor` (`zig build doctor` inside the framework repo) for an environment check**, then scan this page for your stage. If nothing here matches, post in [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) using the checklist at the end.

## 1. Environment & Installation

### Q1. `zig build` complains about version mismatch / syntax errors

Zilt 1.0.1 requires **Zig 0.17.1** (`minimum_zig_version` in `build.zig.zon`). Zig 0.x syntax is not compatible across minors — check `zig version` and switch to 0.17.1.

### Q2. Linux build fails with `pkg-config` or missing GTK / WebKitGTK

The default backend is **GTK4 + WebKitGTK 6.0**. On Debian / Ubuntu:

```sh
sudo apt install pkg-config libgtk-4-dev libwebkitgtk-6.0-dev libx11-dev libxext-dev
```

- For the **GTK3 legacy** backend add `-Dgtk=gtk3` and install `libgtk-3-dev libwebkit2gtk-4.1-dev`;
- The error message lists the missing packages (`pkg-config` probing in `build.zig`);
- The first Linux build can take ~1 minute (build-time `translate-c` on GTK headers); later builds hit the cache. This is expected.

### Q3. Windows missing WebView2 or `makensis`

- Running requires the system **WebView2 Runtime** (bundled with Win11; Windows 10 may need it installed);
- Building the NSIS installer needs `makensis` on `PATH` (`zilt doctor` checks it);
- WebView2 deployment mode is controlled by `ZILT_WEBVIEW2_MODE` (`download / embed / offline / skip`) — see [Platform Matrix](/de/guide/platform-matrix).

### Q4. macOS complains about missing SDK / `codesign`, or `zig build init` is unavailable

Run `xcode-select --install` first. On macOS hosts `zig build init` is a placeholder step — **always create projects with `zilt new`** (see [Getting Started §2](/de/guide/getting-started)).

### Q5. `npm create zilt-app` returns 404

`create-zilt-app` is **not published to the npm registry yet**. Build the CLI inside a cloned framework repo and use `zilt new`, as described in [Getting Started §2](/de/guide/getting-started) (Windows / Linux hosts may also use `ZILT_INIT_TEMPLATE=... zig build init`).

## 2. Creating a Project & Daily Development

### Q6. `zilt new` reports missing templates / `SourceMissing`

`zilt new` reads `src/zilt`, `src/tools`, `packages` and `templates/` from the **current working directory**. Run it from the root of your cloned **zilt framework repository**, not from an arbitrary directory.

### Q7. `zig build run` shows a blank page / 404 / frontend edits don't take effect

Check in order:

1. **Is `frontend.dist` correct?** The `frontend.dist` field in `src/project.zig` must point to the real build output. Vite-based templates use `frontend/dist` (run `cd frontend && npm install && npm run build`, or `zig build frontend` first); for `vanilla`, `dist` is the `frontend/` directory itself.
2. **Assets are embedded at build time**: after editing frontend files, run `zig build run` again (or `zig build frontend` then run). Refreshing the window does not reload embedded assets.
3. If the build log says `[zilt] 前端 dist 遍历失败：资产表为空——先运行 zig build frontend`, the `frontend.dist` directory is missing or misconfigured.
4. If the page navigates to an external URL or a non-allowed origin, check `security.navigation_origins` / `external_links` (default `.deny`).

### Q8. `zig build dev` errors out, or the dev server times out

- `zig build dev` works on all three desktop hosts: Windows uses the built-in `zilt-dev` orchestrator; Linux / macOS use the POSIX script `scripts/dev.sh`, copied into the project by `zilt new` (if missing, re-scaffold or copy `scripts/dev.sh` from the framework repo into your project's `scripts/`). The framework repo itself behaves the same way.
- `dev` starts `frontend.dev_command` (default `npm run dev`) and waits for `frontend.dev_url` (default `http://localhost:5173`) up to `wait_timeout_secs` (default 90s). If the port is taken, change `dev_url` or stop the process using it. Linux / macOS need `bash` (built into macOS; port probing prefers `/dev/tcp` and falls back to `nc -z`).
- If your frontend relies on same-origin cookies / Service Workers, set `frontend.dev_proxy = true` (reverse-proxy mode keeps the app origin; the backend forwards app-scheme requests to the dev server).
- `vanilla` / `htmx` templates have no dev server (`dev_command` / `dev_url` are `null`); `zig build dev` simply runs the app with the current assets — use `zig build run` for daily work.

### Q9. Edits to `src/project.zig` don't apply / app name or icon unchanged

Make sure you are editing `src/project.zig` inside the **generated project root** (not the framework repo), and check whether a flavor file overrides it: `flavors` in `zilt.config.json` and `zilt.<flavor>.json` take precedence over the base values in `project.zig`. Re-run `zig build run` / rebuild the package afterwards.

### Q10. First build is slow / cache directories are huge

`.zig-cache`, `.zilt-cache-assets` and `.zilt-out` are build caches and outputs; they can be deleted safely (the next build recompiles). A slow first Linux build (`translate-c`) is expected.

## 3. IPC, Events & Permissions

### Q11. `invoke` reports missing arguments / returns `undefined`

Custom command argument keys are **not** converted from camelCase to snake_case: if the Zig field is `file_path`, JS must pass `{ file_path: '...' }`. Use `snake_case` in both Zig structs and JS payloads. Only a few built-ins such as `window.create` perform explicit camelCase mapping (full mapping table in [Windows & WebViews](/de/guide/windows-webviews)).

### Q12. Returned strings are garbled or empty

Allocate dynamic strings/slices with `ctx.allocator` (e.g. `std.fmt.allocPrint(ctx.allocator, ...)`); never return stack buffers. Also make sure JSON struct field names match the keys the frontend reads.

### Q13. Frontend calls fail with `PermissionDenied` / command rejected

Zilt is **fail-closed** by default: any command, event, or resource not explicitly authorized is rejected. Check `security` in `src/app_config.zig` / `src/main.zig`:

1. `.commands` must include custom command names; the underlying routes of built-ins used by the frontend (`__zilt.store` / `__zilt.fs` / `__zilt.window` / `__zilt.dialog` …) also occupy `.commands` slots — look them up with `await window.zilt.commands.metadata()`.
2. `.receive_events` must include events subscribed with `on` (`menu`, `hotkey`, `updateInfo`…).
3. Events emitted by the frontend to the backend must be whitelisted in `.events` and have a matching `pub fn` in `events.zig`.
4. Files / HTTP / subprocesses additionally need resource `scopes` (`fs:documents/**`, `http:https://api.example.com/*`, `shell:git`) or a runtime `window.zilt.acl.grant(...)`.
5. `deny_commands` / `deny_events` override everything — check for accidental entries.

### Q14. Events never arrive (`menu` / `hotkey` / `updateInfo` …)

- The event must be listed in `.receive_events`;
- Did the backend use `ctx.emit` (broadcast) or `ctx.emitTo(window_id, ...)` (single window)? For multi-window apps confirm the target window label/id;
- Register `window.zilt.on(...)` during page initialization; cold-start `deepLink` is dispatched after page navigation completes, so you won't miss it;
- In Zig, pass structs directly to `ctx.emit`; no manual serialization needed (`ctx.emitJsonTo` for pre-encoded JSON).

### Q15. `window.zilt` is `undefined`

The `window.zilt` runtime is only injected into pages **loaded by a Zilt app** (embedded assets or configured `dev_url`). Opening `frontend/index.html` in a normal browser or visiting another origin won't have it. For debugging use `window.zilt.webview.devtools()` inside the app.

## 4. Packaging, Signing & Updates

### Q16. Installer / app blocked by SmartScreen or Gatekeeper

Official Releases **do not use commercial signing certificates**: the Windows `setup.exe` is unsigned; the macOS `.app` is ad-hoc signed (no Developer ID, not notarized). For local testing use "More info → Run anyway" / "Open anyway"; for public distribution configure your own certificates and notarization (see [Packaging & Updates §2](/de/guide/packaging-updates)). Every Release also ships `SHA256SUMS.txt` and `release-manifest.json` — verify with `shasum -a 256 -c SHA256SUMS.txt`.

### Q17. Update check/download fails, or signature verification fails

- The manifest `signature` must be signed by the ed25519 private key matching `Config.update.public_key_hex` (generate with `zilt-keygen`, sign with `zilt-sign`); `sha256` must match the update package;
- GitHub Releases mode (`github_repo = "owner/repo"`) reads the asset named **`zilt-manifest.json`** from the Release as the actual manifest;
- The frontend receives `updateInfo` / `updateStaged` / `updaterFailed`; `updaterFailed.payload.stage` tells you `"check"` / `"download"` / `"stage"` and the error;
- `channel = "beta"` accepts both stable and beta manifests; skipped versions are stored in `skipped.json`.

### Q18. Why are macOS updates full-size / not delta?

The entire macOS `.app` bundle is signed, so files can't be patched in place without breaking the signature — bundle updates use **full staging**; bare executables still support delta patches. Windows / Linux support delta patches with automatic rollback on failed health checks.

### Q19. Does a failed update roll back?

Yes. Updates are downloaded/applied to the staged area and verified; a failed health check rolls back to the previous version automatically. With `auto_restart`, macOS launches a detached helper; if the new process exits non-zero, the old version is restored.

## 5. Platform Capability Boundaries

### Q20. `window.zilt.mobile.*` returns `MobileNotAvailable`

`mobile.*`, `barcode`, `nfc`, `push`, `nativePlugins` are mobile-only capabilities. Desktop returns an explicit error instead of faking success. See [Platform Matrix](/de/guide/platform-matrix) for the full boundary list.

### Q21. CDP / `captureScreenshot` / `printToPdf` unavailable

- `webview.cdp`, `captureScreenshot`, `setExtraHeaders`, `printToPdf` and agent virtual input `input.*` are **Windows-only**;
- For cross-platform screenshots use the CLI's `zilt shot` (Windows / macOS / Linux desktop all implemented since v1.0.1-h);
- macOS does not support per-window proxy (`per_window_proxy` is registered as `must_not_have`); child WebView CDP returns `NotSupported` on macOS / Linux;
- Linux child WebView browser accelerators are recorded only; `ws` works on four platforms, `http` on all five; macOS has no streaming channel (binary IPC is framed, not zero-copy).

### Q22. Mobile barcode / NFC / push failures

- `barcode.scan` returns an error with no camera or no permission; `nfc.read` / `write` returns `NfcUnavailable` without hardware; `push.register` returns explicit error codes when APNs / FCM isn't configured or on simulators;
- iOS / Android have compile checks and simulator/emulator CI evidence, but **on-device validation is deferred overall** — test on real devices before shipping.

### Q23. Plugin permission denied / MCP returns `ToolNotAllowed`

- `permissions` in a plugin manifest is only a *request*: the final decision is governed by `Config.plugin_permissions` (`.allow` default / `.prompt` / `.deny`) and user runtime grants — **deny wins**. Use `.prompt` for third-party plugins; CI / headless can override with `ZILT_PLUGIN_PERMISSIONS`;
- `plugin_sandbox = .strict` **refuses to load** plugins when the platform sandbox is insufficient (`.auto` is best-effort);
- MCP tool calls are restricted by the tool-level `tools_allowlist`; tools outside it return `ToolNotAllowed: <name>`. That's by design — configure the allowlist as described in [Mobile, MCP & Debugging](/de/guide/mobile-mcp-agent).

## 6. Mobile Toolchain

### Q24. Android build fails

Requires **JDK 17 + Android SDK + NDK r27**. Run `zilt mobile doctor --platform android` first. Note `zilt mobile build --platform android --release` produces an **AAB (bundleRelease)**, not an APK.

### Q25. iOS simulator Keychain assertion warnings

Ad-hoc signing on the iOS simulator cannot satisfy both the Keychain entitlement and taskgated validation; those assertions are downgraded to warnings and are a known limitation. Real-device behavior should be verified on hardware.

## 7. What to Include When Asking for Help

1. Run `zilt doctor` / `zilt doctor --json` (or `zig build doctor` in the framework repo) and save the full output;
2. Provide `zig version`, Zilt version / commit, host OS and target platform;
3. Give a **minimal reproduction** (ideally a tiny GitHub repo, or trimmed commands / config / code) + the complete error text + expected vs actual behavior;
4. Post in [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) and click **Mark as answer** once solved. Confirmed bugs go through the [Issue forms](https://github.com/WindChenhy/zilt/issues/new/choose); **security vulnerabilities must never be posted publicly** — use [private security advisories](https://github.com/WindChenhy/zilt/security/advisories/new).

> Useful debugging tools: `await window.zilt.webview.devtools()` to open in-app DevTools; `zilt shot <exe> -o shot.png` to capture a screenshot; `window.zilt.log('info', '...')` and the framework log `zilt.log`; `zilt info` for a project config summary.

