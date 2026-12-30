---
i18nFallback: true
---

# Security Model & Capability ACL

::: info 번역 진행 중
이 페이지는 아직 한국어로 번역되지 않아 **아래 본문은 영어 원문**을 표시하고 있습니다. 페이지 하단의 «GitHub에서 이 페이지 수정» 버튼으로 직접 번역에 참여할 수 있습니다. 번역을 마친 뒤 이 안내 블록과 frontmatter의 `i18nFallback: true`를 삭제해 주세요.
:::

The biggest attack surface in a web-tech desktop app is "any JavaScript running in the page can call native backend functions." Zilt's default stance is: **any command, event subscription or event delivery not explicitly allowed by an ACL capability is denied.**

## 1. Capability Allowlists

Declare capabilities per window/origin via `zilt.security.Options` in `src/app_config.zig`:

```zig
const zilt = @import("zilt");

const base_security: zilt.security.Options = .{
    .capabilities = &.{
        .{
            .name = "main-local",
            .commands = &.{"greet", "pingBackend", "__zilt.window"},
            .events = &.{"menu", "hotkey"},
            .receive_events = &.{"menu", "hotkey"},
        },
    },
};

pub const security = base_security;
```

- `name`: capability set identifier.
- `commands`: commands the page may invoke (templates default to `"*"` for local dev convenience — **tighten to explicit commands before shipping**).
- `events`: event names the frontend may `emit` to the backend.
- `receive_events`: event names the frontend may subscribe to with `on` and receive.

Flavor overlays from `zilt.config.json` (`flavor.security.apply`) can further restrict or adjust permissions for `dev` vs `prod` builds.

## 2. Remote Content & Isolation Pattern

- Loading a remote URL (rather than embedded app assets) does not automatically inherit local high-privilege capabilities.
- Zilt implements an **Isolation Pattern**: untrusted frontend code runs inside a sandboxed iframe, and cross-boundary messages are signed (`sealed`) in an isolated context before being forwarded to the backend — reducing the impact of an XSS payload invoking native APIs directly.

## 3. Plugin Runtime Permissions

Out-of-process plugins must pass permission checks for sensitive capabilities (filesystem, notifications, network, shell, etc.). Grants are persisted in `plugin-acl.json` inside the app data directory. Your settings UI can inspect and manage them:

```js
// List pending and granted permissions
const perms = await window.zilt.plugins.permissions.list();

// Respond to a permission prompt
await window.zilt.plugins.permissions.respond(id, true, { remember: true });

// Grant or revoke a permission rule (kind + pattern)
await window.zilt.plugins.permissions.grant('my-plugin', 'fs', 'read:$HOME/Documents/*');
await window.zilt.plugins.permissions.revoke('my-plugin', 'fs', 'read:$HOME/Documents/*');
```

## 4. Supply Chain & Update Verification

- Both delta and full updates verify **ed25519 signatures** and **SHA-256 hashes**, and re-verify target hashes before applying.
- The official plugin registry and multi-source index verify package hashes and origin policies before installation.

## 5. Responsible Disclosure

**Never** open a public issue, Discussion, or PR for an unpatched security vulnerability:

- Report privately: [GitHub Private Security Advisory](https://github.com/WindChenhy/zilt/security/advisories/new)
- Policy & response targets: [SECURITY.md](https://github.com/WindChenhy/zilt/blob/main/SECURITY.md)

> **Audit status (honest disclosure):** Zilt has completed internal deep security audits with archived reports (`docs/security/`), but an **independent third-party security audit has NOT been commissioned or performed yet**. Factor this into your risk assessment for high-compliance environments.
