# Plugin System in Practice

Zilt's Plugin Platform v2 extends native functionality without recompiling the host app, constraining third-party code with **process isolation, permission matrices, and user runtime grants**.

## 1. How Plugins Run

- **Separate supervised processes**: external plugins run as standalone child processes supervised by the host. A plugin crash doesn't take down the host, and supervisors can restart failed plugins.
- **Unified command routing**: commands declared in a plugin's manifest are invoked from JS with normal `invoke` using `'<plugin>.<command>'`.
- **Reverse RPC through host proxies**: plugins don't touch the raw OS directly — they call back into the host for filesystem, HTTP, or menu operations. The host checks declared `permissions` and user grants before executing on the plugin's behalf (**deny overrides allow**).
- **Event subscriptions & settings schemas**: plugins can subscribe to app events (`subscribes`), emit their own events, and declare a JSON Schema for plugin settings that hosts can render as a settings form.

## 2. Mounting Plugins in `Config.plugins`

Each plugin root directory contains `zilt-plugin.json` and its compiled executable entry (`entry` per OS). Declare plugin sources in `src/main.zig`:

```zig
.plugins = &.{
    .{ .path = "plugins/demo" }, // Local path to plugin root directory (contains zilt-plugin.json)
    // Git sources look like "git:owner/repo" — resolved to on-disk paths via tooling before loading.
},
```

For untrusted third-party plugins, tighten these two `Config` settings (details in [Security & ACL](/en/guide/security-acl)):

- `.plugin_sandbox = .auto` (default) or `.strict` — `.strict` refuses to load plugins when the platform can't provide full sandboxing.
- `.plugin_permissions = .prompt` — prompts the user for sensitive permissions (default is `.allow` for backward compatibility). Override in CI/headless via `ZILT_PLUGIN_PERMISSIONS` (`allow` / `prompt` / `deny`).

### Try It with the Built-in `demo` Plugin

The framework repository ships `plugins/demo/zilt-plugin.json` (`name: "demo"`) with commands `echo`, `fail`, `emit`, `hostFs`, `hostHttp`, etc. — used by Zilt's own end-to-end smoke tests:

```js
// Inspect supervised plugin status
const st = await window.zilt.plugins.status();

// Call plugin command as <plugin-name>.<command-name>
const res = await window.zilt.invoke('demo.echo', { text: 'hello plugin' });
console.log(res);
```

## 3. Anatomy of `zilt-plugin.json` (Real Example)

Taken from the real `plugins/demo/zilt-plugin.json` in the repository:

```json
{
  "name": "demo",
  "version": "1.0.0",
  "description": "Demo plugin",
  "platforms": ["windows", "linux", "macos"],
  "entry": {
    "windows": "bin/demo-plugin.exe",
    "linux": "bin/demo-plugin",
    "macos": "bin/demo-plugin"
  },
  "provides": {
    "commands": [
      { "name": "echo", "input": { "type": "object" }, "output": { "type": "object" } }
    ],
    "events": [
      { "name": "demoEvent", "payload": { "type": "object" } }
    ]
  },
  "subscribes": ["windowMoved"],
  "permissions": {
    "fs": ["appData/**"],
    "http": ["http://127.0.0.1:8788/**"]
  },
  "contributes": {
    "settings": {
      "type": "object",
      "properties": {
        "greeting": { "type": "string", "default": "hello" },
        "count": { "type": "integer", "default": 3 },
        "enabled": { "type": "boolean", "default": true }
      }
    }
  }
}
```

Key points:
- `entry` maps OS name → executable path relative to the plugin root (compile per-OS binaries for cross-platform plugins).
- `provides.commands` describes inputs/outputs with JSON Schema; invoked as `<plugin>.<command>` (e.g. `demo.echo`).
- `permissions` is what the plugin **requests**; actual access still depends on host `plugin_permissions` policy and user grants.
- `contributes.settings` is JSON Schema (`string`, `integer`, `boolean`, `array`, defaults, `enum`, `nullable`, etc.).

## 4. Frontend Plugin Management API (`window.zilt.plugins`)

```js
// Supervision status
const status = await window.zilt.plugins.status();

// Restart a crashed or misbehaving plugin
await window.zilt.plugins.restart('demo');

// Settings schema + current values, and update one key
const settings = await window.zilt.plugins.settings('demo');
await window.zilt.plugins.setSetting('demo', 'count', 5);

// Runtime permission grants (persisted in <appData>/plugin-acl.json)
const perms = await window.zilt.plugins.permissions.list();

// Respond to a permission prompt (opts.remember persists the choice)
await window.zilt.plugins.permissions.respond(requestId, true, { remember: true });

// Directly grant or revoke a permission rule
await window.zilt.plugins.permissions.grant('demo', 'fs', 'appData/**');
await window.zilt.plugins.permissions.revoke('demo', 'fs', 'appData/**');
```

## 5. Official Plugins & Authoring References

- The framework repository ships **30 official plugins** (10 Node `.mjs` plugins + 20 pure Zig native binary plugins including `vault`, `s3`, `excel`, `compress`) plus a curated official registry index (multi-source registry with package hash/origin verification).
- **Full Plugin API Reference**: [`docs/PLUGIN_API.md`](https://github.com/WindChenhy/zilt/blob/main/docs/PLUGIN_API.md) — generated from source by `zig build gen-plugin-api` and enforced in CI (manifest v2 fields, reverse RPC protocol, permission matrix).
- Best hands-on examples: source of official plugins under `plugins/`, and `plugins/demo` which exercises echo/fail/emit, host filesystem proxy, host HTTP proxy, menu items, and settings.

::: tip Published a plugin?
Share it in [Discussions Show and tell](https://github.com/WindChenhy/zilt/discussions/categories/show-and-tell) with a GitHub repo link and usage example — once proven useful, open an issue to request inclusion in the curated official index.
:::
