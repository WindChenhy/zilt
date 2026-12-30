# Security Model & Capability ACL in Practice

The biggest attack surface in a web-tech desktop app is arbitrary JavaScript (injected via XSS or bundled npm dependencies) reaching native backend functions. Zilt is **fail-closed by default**: any command, event emission or event subscription not explicitly allowed by an ACL capability is denied.

## 1. `Capability`: Per-Window & Per-Origin Authorization

`security.Options` in `src/app_config.zig` holds a list of `Capability` structs (`src/zilt/security.zig`):

```zig
pub const Capability = struct {
    name: []const u8,
    windows: []const []const u8 = &.{"main"},     // Window labels this capability applies to
    local: bool = true,                          // Apply to local app origin
    remote_origins: []const []const u8 = &.{},   // Additional remote origins allowed
    commands: []const []const u8 = &.{},         // Commands callable (supports "*")
    events: []const []const u8 = &.{},           // Events allowed to emit
    receive_events: []const []const u8 = &.{},   // Events allowed to subscribe/receive
    scopes: []const []const u8 = &.{},           // Resource scopes (fs/shell/http patterns)
};
```

### Least-Privilege Multi-Window Example

Give your main window full access, but only let a secondary `"about"` window close itself:

```zig
const zilt = @import("zilt");

const security: zilt.security.Options = .{
    .csp = "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'",
    .external_links = .system_browser, // Default is .deny! system_browser opens external URLs safely
    .capabilities = &.{
        .{
            .name = "main-full",
            .windows = &.{"main"},
            .commands = &.{ "greet", "login", "readNote", "__zilt.store", "__zilt.window" },
            .events = &.{ "frontendLog" },
            .receive_events = &.{ "menu", "hotkey", "updateInfo", "updateStaged" },
            .scopes = &.{
                "fs:appData/**",
                "fs:documents/*.txt",              // Only .txt files inside Documents
                "http:https://api.example.com/*",  // Only this API host
                "shell:git",                       // Allow spawning git subprocesses
            },
        },
        .{
            .name = "about-limited",
            .windows = &.{"about"},
            .commands = &.{ "__zilt.window" },
        },
    },
};
```

**About `"*"` and builtin command names**: scaffold templates default to `.commands = &.{"*"}` for local convenience — **tighten to an explicit list before shipping**. Custom commands use their function names. Built-in APIs route through builtin method names such as `"__zilt.store"`, `"__zilt.fs"`, `"__zilt.window"` — list those exact names in `commands` when allowing specific built-ins.

## 2. Global `security.Options` Flags

| Field | Default | Purpose & tips |
|---|---|---|
| `csp` | `null` | Content-Security-Policy string for app pages. Production apps should avoid `'unsafe-eval'` |
| `headers` | `&.{}` | Extra HTTP response headers for custom-scheme responses (`Header{ .name, .value }`) |
| `navigation_origins` | `&.{}` | Allowed target origins for page navigation (top-level URL changes) |
| `external_links` | **`.deny`** | External link policy: `.allow` / `.system_browser` / `.deny`. **Denied by default** — set `.system_browser` if links should open in the OS browser |
| `capabilities` | `&.{}` | Capability list above |
| `deny_commands` | `&.{}` | **Explicit denylist — overrides every capability allow rule** |
| `deny_events` | `&.{}` | Explicitly denied event names (also overrides allows) |
| `dev_relaxed` | `false` | Relaxed dev mode; keep `false` in release builds |
| `freeze_prototype` | `false` | Freezes `window.zilt` and built-in prototypes (`Object`, `Array`, `Function`, etc.) at runtime to prevent prototype pollution attacks (recommended) |
| `app_schemes` | `&.{}` | Whitelist of custom app URL schemes. `file:` / `data:` are never treated as trusted local origins |

## 3. Resource Scopes: Allowing a Command ≠ Allowing Any File or URL

Zilt enforces **resource-level scopes** on `fs`, `shell`, and `http` operations:

1. **Scope pattern syntax** (`"<kind>:<pattern>"`):
   - Filesystem: `"fs:appData/**"`, `"fs:documents/**"`, `"fs:documents/*.md"` (`documents`, `desktop`, `downloads`, etc. map to `fs` scope roots)
   - Subprocesses / Shell: `"shell:git"` (executable name / pattern)
   - HTTP: `"http:https://api.example.com/*"` (URL prefix wildcard)
2. **When scope enforcement turns on**: as soon as **either** (a) any compile-time capability declares non-empty `scopes`, **or** (b) any runtime grant exists — **all** `fs` / `http` / `shell` resource accesses are checked against scopes. Before either exists, legacy unscoped allow behavior applies to allowlisted commands.
3. **Union semantics**: compile-time `scopes` and runtime user grants are **merged (union)** — runtime grants add allowances on top of compile-time policy.

### Fixing `PermissionDenied` on `fs` / `http` / `process`

Suppose your code calls `window.zilt.fs.read('note.txt', 'documents')` and gets `PermissionDenied` because `"fs:documents/**"` isn't in `scopes`. You have two clean options:

- **Static scope (best for shipping apps)**: add `"fs:documents/*.txt"` to `Capability.scopes` in `app_config.zig`.
- **Runtime user consent (best for editors / file pickers)**: ask permission at runtime and persist it in `<appData>/acl.json` (survives restarts):

```js
const grants = await window.zilt.acl.list();

// kind is 'fs' | 'shell' | 'http'
await window.zilt.acl.grant('fs', 'documents/**');
await window.zilt.acl.revoke('fs', 'documents/**');
```

## 4. Isolation Pattern (Encrypted Cross-Context IPC)

Zilt's Isolation Pattern (aligned with Tauri Isolation) puts your app frontend inside a **sandboxed iframe with a random origin**. `invoke` calls from inside are sealed with **WebCrypto AES-256-GCM** into `{n, s}` envelopes; the Zig backend decrypts and verifies them before dispatching. **Plaintext invokes are rejected** — so even if an outer shell script is compromised, it cannot forge backend commands.

Enable it in `src/main.zig`:

```zig
.isolation = .{
    // 64 hex chars = 32-byte AES-256-GCM key. Generate your own random key per app
    // and keep it out of public repos (the example below is obviously non-random).
    .key_hex = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff",
},
```

Your frontend still calls normal `window.zilt.invoke` — the runtime seals messages automatically via `isoSeal`. `Config.isolation` (`Isolation{ .key_hex }`) supplies the key and works alongside `security.Options.isolation`.

## 5. Plugin Sandbox & Permission Policy

When loading out-of-process plugins, `zilt.Config` exposes two knobs:

| Option | Values (default) | Meaning |
|---|---|---|
| `plugin_sandbox` | `.auto` (default) / `.off` / `.strict` | `.auto` applies best-effort OS resource limits / FS/network isolation where available; `.strict` **refuses to load plugins** if the platform cannot provide full sandboxing |
| `plugin_permissions` | `.allow` (default) / `.prompt` / `.deny` | Runtime plugin permission policy. Set `.prompt` for untrusted third-party plugins so sensitive calls prompt the user |

For CI or headless test runs, set the `ZILT_PLUGIN_PERMISSIONS` environment variable (`allow` / `prompt` / `deny`) to override `plugin_permissions` and avoid hanging on permission dialogs. User decisions persist in `<appData>/plugin-acl.json`.

Manage grants from your settings UI via `window.zilt.plugins.permissions.*` (`list`, `respond`, `grant`, `revoke`) — see [Plugins](/en/guide/plugins).

## 6. Reporting Vulnerabilities & Audit Status

- **Never** disclose unpatched vulnerabilities in public Issues, Discussions, or PRs. Use [GitHub Private Security Advisories](https://github.com/WindChenhy/zilt/security/advisories/new) (see [SECURITY.md](https://github.com/WindChenhy/zilt/blob/main/SECURITY.md)).
- **Honest audit status**: internal deep audits are archived in `docs/security/`, but an **independent third-party security audit has not been commissioned yet**.
