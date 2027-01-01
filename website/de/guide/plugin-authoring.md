---
i18nFallback: true
---

# Authoring & Importing Plugins

::: info Übersetzung ausstehend
Diese Seite wurde noch nicht ins Deutsche übersetzt: **Der folgende Text ist das englische Original**. Du kannst die Übersetzung direkt über den Button „Diese Seite auf GitHub bearbeiten“ unten auf der Seite unterstützen. Entferne nach der Übersetzung diesen Hinweis sowie `i18nFallback: true` aus dem Frontmatter.
:::

Scaffold a plugin from scratch, debug and test it locally, wire it into a host app, and import existing plugins from a registry, Git, or the official collection.

This page is the hands-on follow-up to [Plugin System](/de/guide/plugins): that page covers the runtime model, manifest, host mounting and frontend management API; this page covers **how to build one, run it, install it into a project, and publish it**. For ready-made official plugins see [Official Plugins Catalog](/de/guide/official-plugins).

## 1. Choose a plugin flavor

Out-of-process plugins speak the **MCP stdio line protocol** (one JSON-RPC 2.0 message per line) and are language-agnostic. Zilt ships three scaffolds:

| Command | Language / SDK | Best for | Notes |
|---|---|---|---|
| `zilt plugin new <name>` | Node (zero dependencies, hand-written line protocol) | Quick prototypes, learning the protocol | Optional `--with-settings` / `--with-menu` generate settings and menu contribution examples |
| `zilt plugin new <name> --ts` | Node + `@zilt/plugin-sdk` (typed declarations, `checkJs` type checking) | **Most business plugins (recommended)** | Typed reverse RPC, settings tool, `zilt-plugin.mock.mjs` mock tests and `zilt-plugin-test` runner out of the box |
| `zilt plugin new <name> --zig` | Zig + `packages/plugin-kit` | Single native binary with no Node runtime dependency | `zig build` produces `zig-out/bin/<name>`; use `--plugin-kit-path` to point at local `packages/plugin-kit` |

::: warning Platform boundary
Out-of-process plugins are supported on the three desktop platforms only (Windows / Linux / macOS); iOS / Android cannot spawn external child processes. For mobile extensions use the built-in mobile APIs or the compiled-in native plugin table `window.zilt.nativePlugins` (the same `<plugin>.<command>` call transparently falls back to a native plugin implementation on mobile).
:::

## 2. Five-minute scaffold (`--ts`)

```sh
zilt plugin new my-plugin --ts
cd my-plugin
npm install            # installs @zilt/plugin-sdk and TypeScript
npm run typecheck      # tsc --checkJs type checking
npm test               # zilt-plugin-test . (reads zilt-plugin.test.json + mock host)
```

> If `@zilt/plugin-sdk` is not available from npm in your offline environment, point the dependency at the local package in the framework repository: `npm install --save file:<path-to-zilt>/packages/plugin-sdk-ts`.

Generated project layout:

```text
my-plugin/
├─ zilt-plugin.json          # manifest v2: commands/events/permissions/settings schema
├─ bin/my-plugin.mjs         # MCP stdio plugin entry
├─ package.json              # npm test = zilt-plugin-test .
├─ tsconfig.json             # allowJs + checkJs; JSDoc comments are the types
├─ zilt-plugin.test.json     # contract cases: calls + expect / expectError
├─ zilt-plugin.mock.mjs      # in-memory mock host (settings / fs / httpRoutes)
└─ README.md
```

`--ts` / `--zig` templates already include a settings tool, so `--with-settings` / `--with-menu` are not supported with them; `--plugin-kit-path` is valid only with `--zig`.

## 3. Writing tool logic

Every command a plugin exposes to the frontend is an MCP tool whose name must match manifest `provides.commands`. Complete example with settings lookup and event forwarding:

```json
// zilt-plugin.json
{
  "name": "my-plugin",
  "version": "0.1.0",
  "description": "my-plugin — Zilt plugin (@zilt/plugin-sdk)",
  "platforms": ["windows", "linux", "macos"],
  "entry": {
    "windows": "bin/my-plugin.mjs",
    "linux": "bin/my-plugin.mjs",
    "macos": "bin/my-plugin.mjs"
  },
  "provides": {
    "commands": [
      { "name": "greet", "input": { "type": "object" }, "output": { "type": "object" } }
    ],
    "events": ["moved"]
  },
  "subscribes": ["windowMoved"],
  "permissions": {},
  "contributes": {
    "settings": {
      "type": "object",
      "properties": {
        "greeting": { "type": "string", "default": "Hello" }
      },
      "required": ["greeting"]
    }
  }
}
```

```js
// bin/my-plugin.mjs
import { servePlugin } from '@zilt/plugin-sdk';

servePlugin({
  name: 'my-plugin',
  version: '0.1.0',
  tools: [
    {
      name: 'greet',
      description: 'Read a setting and return a greeting',
      inputSchema: {
        type: 'object',
        properties: { name: { type: 'string' } },
        required: ['name'],
      },
      async handler(args, ctx) {
        if (!args.name) throw new Error('name is required');
        const greeting = await ctx.host.settings.get('greeting');
        return { message: `${greeting}, ${args.name}!` };
      },
    },
  ],
  onEvent(event, payload, ctx) {
    // Forward host windowMoved event as the plugin event "moved"
    if (event === 'windowMoved') ctx.emit('moved', payload ?? {});
  },
});
```

Protocol and conventions:

- **One JSON-RPC message per line**: `initialize` → `tools/list` → `tools/call`. On load the host verifies that **all** tool names returned by `tools/list` are in manifest `provides.commands`, otherwise loading fails;
- **Every response must be a single line** (the host frames by `\n`). `servePlugin` guarantees this; with a hand-written Node entry never print debug output to stdout — log to stderr (`ctx.log(...)` in the SDK; host logs carry the `[plugin:<name>]` prefix);
- **Return values**: a handler returns a string or JSON-serializable value; the host parses `content[0].text` as the command result and hands it to the frontend. A thrown `Error` becomes a JSON-RPC error;
- **Timeouts & reclamation**: a tool call times out after **20 seconds**; idle plugins are reclaimed after **120 seconds**; a crashed plugin restarts with 1s / 2s / 4s backoff, at most 3 times within 5 minutes, then enters `disabled` and can be recovered via `window.zilt.plugins.restart('<name>')`.

## 4. Files and network: go through host reverse RPC

Plugin processes cannot sidestep permissions: reading files, making HTTP requests and reading/writing settings must go through the host's reverse RPC proxies (`zilt/fs` / `zilt/http` / `zilt/settings`). The host evaluates every request against manifest `permissions`, the `Config.plugin_permissions` policy and runtime user grants (**deny wins**).

```json
{
  "permissions": {
    "fs": ["appData/**"],
    "http": ["https://api.example.com/**"]
  }
}
```

```js
// @zilt/plugin-sdk wraps reverse RPC for you (no hand-written JSON-RPC lines)
const text = await ctx.host.fs.readText({ scope: 'appData', path: 'notes/a.txt' });
await ctx.host.fs.write({ scope: 'appData', path: 'notes/a.txt', data: text });
const entries = await ctx.host.fs.list({ scope: 'appData', path: 'notes' });

const res = await ctx.host.http.get('https://api.example.com/items');
const items = JSON.parse(res.text);

const theme = await ctx.host.settings.get('greeting');
```

Key points:

- `permissions.fs` is a list of scope globs (e.g. `appData/**`), `permissions.http` is a list of URL globs; `https://host/*` matches a single path segment — use `https://host/**` for multi-segment paths;
- Errors raised by `ctx.host` are `HostRpcError` with a stable `err.reason` (e.g. `ScopeDenied`, `NotFound`, `Blocked`, `Timeout`, `UnknownSettingKey`) for frontend error handling;
- Reverse RPC concurrency is bounded (4 per plugin, 16 global); excess requests return `Busy`; cooperative cancellation via `zilt/cancel` is handled by the SDK/host;
- Other limits: `zilt/fs` reads/writes up to 32 MiB per call; `zilt/http` allows http(s) only, 8 MiB request/response bodies, timeout ≤15s, and **does not follow redirects** (3xx returned as-is);
- When writing raw plugins in any language without the SDK, reverse requests are single-line JSON-RPC too: `{"jsonrpc":"2.0","id":1,"method":"zilt/http","params":{...}}`. See [`docs/PLUGIN_API.md`](https://github.com/WindChenhy/zilt/blob/main/docs/PLUGIN_API.md) for field details.

## 5. Settings, menus and events

### Settings (`contributes.settings`)

Declare settings with a JSON Schema subset supporting `string` / `integer` / `number` / `boolean` / `array`, `default`, `enum`, `nullable`, `description` and root-level `required`. The frontend can render and edit them directly:

```js
const { schema, values } = await window.zilt.plugins.settings('my-plugin');
await window.zilt.plugins.setSetting('my-plugin', 'greeting', 'Hi');
```

Settings are persisted at `<appData>/plugins/<name>/settings.json` (limits: 64 KiB file, 16 KiB per value, 128 keys). **Settings are not a secret store**: tokens / API keys must come from environment variables (official plugins do the same, e.g. `GITHUB_TOKEN`, `ZILT_LLM_API_KEY`) — never write them to settings or logs.

### Menus (`contributes.menus`)

```json
{
  "contributes": {
    "menus": [
      { "location": "app", "id": "app-greet", "label": "Greet", "command": "greet", "accel": "Ctrl+Alt+G" },
      { "location": "tray", "id": "tray-greet", "label": "Greet (tray)", "command": "greet" }
    ]
  }
}
```

`location` is `app` (window menu bar) or `tray` (tray menu); `id` is unique within the plugin; `command` must be listed in `provides.commands`. Clicks route to `<plugin>.<command>`; disabled plugins do not appear in menus.

### Events

- Plugin → frontend: `provides.events` is the whitelist. `ctx.emit('moved', {...})` surfaces on the frontend as the `pluginEvent` event:

```js
const off = window.zilt.on('pluginEvent', ({ event, payload }) => {
  if (event === 'moved') console.log('plugin moved:', payload);
});
```

- Host → plugin: list host events to subscribe to in manifest `subscribes` (e.g. `windowMoved`); the SDK calls `onEvent(event, payload, ctx)`.

## 6. Local debugging and testing

```sh
zilt plugin check .                                 # validate manifest, entry existence and command/event surface
zilt plugin dev . --no-watch --call 'hello={"name":"Zilt"}'   # standalone MCP host: handshake + tools/list + call
zilt plugin dev .                                   # watch files and re-handshake on change
zilt plugin test .                                  # run zilt-plugin.test.json; exit 1 on failure
npm test                                            # TS SDK runner: loads the mock host in zilt-plugin.mock.mjs
```

- The built-in `zilt plugin test` runner executes `calls` from `zilt-plugin.test.json`, supporting `expect.text` (exact match on `content[0].text`) and `expectError` (matches error message / stable error name);
- `zilt-plugin-test` (`npm test`) additionally loads a mock host: reverse requests to `zilt/fs` / `zilt/http` / `zilt/settings` are routed to an in-memory mock, needing neither real file permissions nor network.

```json
// zilt-plugin.test.json
{
  "calls": [
    { "name": "hello", "arguments": { "name": "Zilt" }, "expect": { "text": "{\"hello\":\"Zilt\"}" } },
    { "name": "settings", "arguments": { "action": "bogus" }, "expectError": "InvalidSettingsAction" }
  ]
}
```

```js
// zilt-plugin.mock.mjs (generated by the --ts template)
export default {
  settings: { greeting: 'hello' },
  files: { 'appData:example.txt': 'hello from mock fs' },
  httpRoutes: { 'https://example.com/ok': { status: 200, body: 'ok' } },
};
```

Both `zilt plugin dev` and `zilt plugin test` accept `--json` (machine-readable output on stdout) for CI.

## 7. Wiring into a host: local loading and permissions

Three steps to load a plugin directory in your Zilt app:

**1) Place it where the app can reach it**

`zilt plugin add` installs into the app's `plugins/<name>/` by default; during manual development copy the plugin directory into `plugins/my-plugin/` (path is relative to the app's working directory and must exist at launch).

**2) Declare it in `zilt.Config` in `src/main.zig`**

```zig
const config: zilt.Config = .{
    // ... existing fields (commands / events / assets / security / app_id ...)
    .plugins = &.{
        .{ .path = "plugins/my-plugin" },
    },
    .plugin_sandbox = .auto,       // default: enforce sandbox when available, degrade otherwise
    .plugin_permissions = .prompt, // recommended for third-party plugins: ask user before sensitive access
};
```

- `plugin_sandbox`: `.auto` (default; enforce OS-level isolation when available, degrade and log if not) / `.off` (legacy cooperative mode) / `.strict` (refuse to load if platform sandboxing is unavailable);
- `plugin_permissions`: `.allow` (default; manifest declaration is enough, backwards compatible) / `.prompt` (ask the user, 30s timeout treated as deny) / `.deny` (only pre-granted entries); CI / headless can override with `ZILT_PLUGIN_PERMISSIONS=allow|prompt|deny`. User grants persist in `<appData>/plugin-acl.json`.

**3) Allow commands in ACL and call them**

The default template capability uses `commands = &.{"*"}`, so calls work out of the box; after tightening the allowlist per [Security & ACL](/de/guide/security-acl), add each plugin command exposed to that window **explicitly** to capability `commands`:

```zig
.commands = &.{ "my-plugin.greet" }, // capability commands match exact names or "*"
```

```js
const res = await window.zilt.invoke('my-plugin.greet', { name: 'Zilt' });
console.log(res); // { message: "Hello, Zilt!" }

const list = await window.zilt.plugins.status(); // supervision status: state/pid/restarts/sandboxMode/inflight
```

> To block a plugin's commands entirely, use `plugin-name.*` in `security.deny_commands` (`deny_commands` supports wildcards and rejects conflicting commands at load time).

Node entry runtime resolution order: environment variable `ZILT_PLUGIN_NODE` → `runtimes/node/node` (or `node`) alongside the host executable → `node` on system PATH. When shipping an app, bundle a Node runtime alongside it or switch to a native `--zig` binary.

## 8. Importing existing plugins

### 8.1 Install with `zilt plugin add` from registry / Git / local repo

```sh
zilt plugin search cron                  # search the registry
zilt plugin info cron                    # version, permissions, description
zilt plugin add cron --yes               # registry short name; installs to plugins/cron and writes plugins.lock.json
zilt plugin add owner/repo               # GitHub repository (owner/repo)
zilt plugin add https://example.com/x.git --rev v1.2.0
zilt plugin add ./my-plugin --dir plugins   # local git repository path
zilt plugin list                         # installed plugins + lock status
zilt plugin verify                       # recompute tree/manifest hashes + permission snapshot vs lock
zilt plugin update cron --yes            # upgrade; --all upgrades everything
zilt plugin remove cron                  # uninstall (refused while referenced by Config.plugins; --force skips check)
```

Key points:

- **Source forms**: `name[@version range]` (registry short name; supports `^1.2.0`, `~`, `>=`, `||` and other semver ranges), `owner/repo`, any git URL, or a local git repository path (installed via `git clone`);
- **Install location**: `plugins/<name>/` by default, change root with `--dir <dir>`; pin a version with `--rev <rev>`; `--force` allows replacing an existing directory (permission diff + rollback-safe replace);
- **Permission confirmation**: installing from a registry with declared `fs` / `http` permissions requires `--yes` (or `ZILT_PLUGIN_PERMISSIONS=allow`); upgrades print added/removed permissions and require confirmation — nothing is written before confirmation;
- **`plugins.lock.json`**: records `dir` / `source` / `rev` / `manifest_sha256` / `tree_sha256` / `permissions` etc.; commit it and run `zilt plugin verify` in CI to check integrity;
- **Registry sources**: `ZILT_PLUGIN_REGISTRIES` (multiple sources separated by `;` or newlines, optional `loc|pubkey` pinning) takes precedence; falls back to `ZILT_PLUGIN_REGISTRY`; setting `ZILT_PLUGIN_REGISTRY_PUBKEY` enforces `.sig` signature verification;
- Installing does not edit your app source: add the path to `.plugins` in `src/main.zig` and rebuild with `zig build`;
- Operations helpers: `zilt plugin logs <name> [-f]` prints/follows plugin logs; `zilt plugin status` reads the status snapshot written by the host.

### 8.2 Importing official plugins

Official plugins live in the framework repository under `plugins/official/` (30 total: 10 zero-dependency Node `.mjs` plugins + 20 pure Zig native binary plugins) and are **never auto-loaded**. Running `zig build` in the framework repository installs complete plugin directories to `zig-out/plugins/official/<name>/`:

- 10 Node plugins (`archive` / `backup` / `cron` / `crypto` / `diff` / `github` / `llm` / `markdown` / `rss` / `upload`): copy `plugins/official/<name>/` into your app's `plugins/<name>/`, or point `Config.plugins` at that directory;
- 20 pure Zig native plugins (`vault` / `s3` / `webhook` / `compress` / `excel` / `notes` / `image-info` / `data-convert` / `json-schema` / `template` / `mime` / `datetime` / `semver` / `dotenv` / `text-utils` / `path-tools` / `calculator` / `color` / `uuid` / `validate`): use the build output directory `zig-out/plugins/official/<name>/` (contains `zilt-plugin.json` and `bin/<name>[.exe]`, no Node dependency);
- If your registry publishes official plugins, `zilt plugin add <name> --yes` works too (still add the path to `Config.plugins`);
- Capabilities, command arguments, permissions and call examples are in the **[Official Plugins Catalog](/de/guide/official-plugins)**.

### 8.3 Manual mounting (no lock file)

For local debugging you can drop any plugin directory into your project's `plugins/` and point `.path` in `Config.plugins` at it (see previous section) — no `plugins.lock.json` or hash verification involved. For distribution prefer registry / `plugin add` + `plugin verify`.

## 9. Publishing a plugin

1. Initialize the plugin directory as a git repository (publishing needs `git origin` and `rev`); ensure manifest `entry` exists and is executable on the current platform;
2. Bump the version (strict semver increase required over the highest published version);
3. Generate/update the registry v2 index offline:

```sh
zilt plugin publish . --out registry.json
zilt plugin publish . --registry ../my-registry/registry.json \
  --sign-key "$ZILT_SIGN_KEY" --sequence 2
```

`publish` emits entries with `name / version / repo / rev / checksum / permissions / min_zilt / sandbox`; `checksum` is the working-tree hash (excludes `.git/`, `node_modules/`, `plugins.lock.json`; rejects symlinks; clones use `core.autocrlf=false` for cross-platform consistency). `--sign-key` (or env `ZILT_REGISTRY_SIGN_KEY` / `ZILT_SIGN_KEY`) ed25519-signs the raw index bytes with a 32-byte seed and writes `<registry>.sig`; `--sequence` monotonic increment guards against rollback; published versions cannot be removed or rewritten.

Native binary plugins (such as `vault`, `s3`, `excel`, `compress`) can also declare prebuilt platform packages in `targets` via `--target <os-arch>=<local zip>` (repeatable, with optional `--target-url-prefix <prefix>`):

```sh
zilt plugin publish . --registry registry.json \
  --target windows-x64=./dist/win.zip --target linux-x64=./dist/linux.zip
```

On install/upgrade, `zilt plugin add` / `plugin update` prefers a matching prebuilt package for the current platform (exact `<os>-<arch>` first, macOS may fall back to `macos-universal`), verifies the zip byte SHA-256, and safely extracts it; if no target matches it falls back to the source repository install.

Verify offline before shipping:

```sh
zilt plugin registry verify registry.json --pubkey "$ZILT_PLUGIN_REGISTRY_PUBKEY" --require-signature
```

See [`docs/PLUGIN_API.md`](https://github.com/WindChenhy/zilt/blob/main/docs/PLUGIN_API.md) §8 and [Security & ACL](/de/guide/security-acl) for registry and signature details.

## 10. Best practices & checklist

**✅ Do**

- Prefer the `--ts` template: typed `ctx.host`, mock tests and contract test file come ready;
- Minimize permissions: keep `permissions` empty for pure-computation plugins; for files/network declare only exact scopes/URLs;
- Reach host resources only through reverse RPC (never `fetch` / `node:fs` / `node:http(s)` / `child_process` directly); read secrets from environment variables only;
- Cover happy paths, boundaries and error cases in `zilt-plugin.test.json`; run `zilt plugin check` + `zilt plugin test` in CI;
- Set `.plugin_permissions = .prompt` for third-party plugins, commit `plugins.lock.json` and run `zilt plugin verify`.

**❌ Don't**

- Don't return tool names from `tools/list` that the manifest does not declare (loading fails);
- Don't print anything other than JSON-RPC to stdout (breaks single-line framing);
- Don't store tokens/passwords in `contributes.settings` (settings are not a secret store and persist in plaintext);
- Don't expect `https://host/*` to match multi-level paths (`*` matches one segment only); don't hand plugins a wildcard fs scope;
- Don't rewrite published registry versions or delete old versions (`publish` / `verify` reject it).

**Checklist**

- [ ] `name` matches `[a-z][a-z0-9-]*` (≤32); `version` is strict semver
- [ ] `entry` exists on every declared platform; `tools/list` ⊆ `provides.commands`
- [ ] Every response is a single JSON-RPC line; logs go to stderr
- [ ] `permissions.fs` / `permissions.http` are minimal; use `/**` when `*` cannot cross path segments
- [ ] `zilt plugin check .`, `zilt plugin test .` and `npm test` all pass
- [ ] Host `Config.plugins`, capability `commands`, `plugin_sandbox` / `plugin_permissions` are configured
- [ ] `plugins.lock.json` is committed and `zilt plugin verify` passes
- [ ] Version bumped before publishing; `registry verify` passes signature check

## 11. Next steps

- Runtime model, manifest fields and frontend management API: [Plugin System](/de/guide/plugins)
- Ready-made official plugins and call examples: [Official Plugins Catalog](/de/guide/official-plugins)
- Permission policies and sandbox matrix: [Security & ACL](/de/guide/security-acl)
- Source-generated full protocol reference: [`docs/PLUGIN_API.md`](https://github.com/WindChenhy/zilt/blob/main/docs/PLUGIN_API.md)

