# Zilt Community Hub

Zilt's community lives entirely on **GitHub**: no extra accounts, no closed chat groups, and every useful question and answer stays public and searchable.

👉 **Community forum**: [github.com/WindChenhy/zilt/discussions](https://github.com/WindChenhy/zilt/discussions)

**English speakers are warmly welcome** — you can post in English in any category, including Q&A and Ideas.

## 0. New Here? Learning Entry Points

Before asking, these docs help you get productive faster:

| Where you are | Start here |
|---|---|
| First time with Zilt, not sure where to begin | [Learning Path & Core Concepts](/en/guide/learning-path) — project layout, core concepts and a seven-step roadmap |
| Want a template-specific guided tutorial | [Tutorials Overview](/en/guide/tutorials) — Notes App (Vanilla), Todo List (Vanilla), Todo List (React + TypeScript) |
| Looking for an API / config field / event | [API & Config Cheatsheet](/en/guide/api-cheatsheet) |
| Errors, setup issues or platform limits | [FAQ & Troubleshooting](/en/guide/faq), [Platform Matrix](/en/guide/platform-matrix) |

## 1. Where to Post

| Category | Link | What belongs there |
|---|---|---|
| 📣 Announcements | [Announcements](https://github.com/WindChenhy/zilt/discussions/categories/announcements) | Release notes, roadmap updates, community guidelines (start with the [Welcome thread](https://github.com/WindChenhy/zilt/discussions/1)) |
| 🙋 Q&A | [Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) | Setup issues, API questions, build/runtime errors. Click **Mark as answer** when solved so others can find it |
| 💡 Ideas | [Ideas](https://github.com/WindChenhy/zilt/discussions/categories/ideas) | Unpolished feature ideas, API design discussions, RFCs. Converged proposals can be converted to issues |
| 🎨 Show and tell | [Show and tell](https://github.com/WindChenhy/zilt/discussions/categories/show-and-tell) | Show off apps you built with Zilt — screenshots, downloads, source links welcome |
| 🗳️ Polls | [Polls](https://github.com/WindChenhy/zilt/discussions/categories/polls) | Community votes on next platform support, plugins, or roadmap priorities |
| 💬 General | [General](https://github.com/WindChenhy/zilt/discussions/categories/general) | Introductions, general chat, or anything that doesn't fit elsewhere |

## 2. How to Get Fast, Helpful Answers

Zilt is currently maintained by a single maintainer (solo, open-source spare-time basis). Complete reports get fixed much faster. Please include:

1. **Zig version** (`zig version` — currently `0.17.1`) and **Zilt version / commit**.
2. **Host OS** (e.g., Windows 11 x64, macOS 15 arm64, Ubuntu 24.04) and **target platform**.
3. **Doctor output**: full output of `zilt doctor` (or `zig build doctor` inside the framework repo).
4. **Minimal reproduction**: ideally a small GitHub repo link, or minimal code/config snippets.
5. **Expected vs actual behavior**: full error text (not a cropped half-screenshot), plus screenshots if relevant.

## 3. Issues, Security & Contributing

- **Bug reports**: [New Issue](https://github.com/WindChenhy/zilt/issues/new/choose) → **Bug report** YAML form (auto-labeled `bug`). Confirmed defects belong in Issues.
- **Feature requests**: use the **Feature request** form for well-scoped proposals; discuss fuzzy ideas in Ideas first.
- **Security vulnerabilities**: **never post publicly** — report via [Private Security Advisories](https://github.com/WindChenhy/zilt/security/advisories/new).
- **Good first issues**: [browse `good first issue` tasks](https://github.com/WindChenhy/zilt/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22).
- **Contributing guide**: [CONTRIBUTING.md](https://github.com/WindChenhy/zilt/blob/main/CONTRIBUTING.md) (test gates, capability-list rules, PR process).

## 4. Roadmap & Governance (Public by Design)

All decisions, API-freeze commitments, and release evidence live versioned alongside the code in `docs/`:

- 📅 [ROADMAP.md](https://github.com/WindChenhy/zilt/blob/main/docs/ROADMAP.md) — release slices and progress
- 🧊 [API_FREEZE.md](https://github.com/WindChenhy/zilt/blob/main/docs/API_FREEZE.md) — frozen 1.0 API list (deprecations require ≥2 minor release windows)
- 🧪 [ACCEPTANCE_v1.0.1.md](https://github.com/WindChenhy/zilt/blob/main/docs/ACCEPTANCE_v1.0.1.md) — test & CI evidence for v1.0.1
- 📝 [RELEASE_NOTES_1.0.1.md](https://github.com/WindChenhy/zilt/blob/main/docs/RELEASE_NOTES_1.0.1.md) — latest release notes
- 🔐 [SECURITY.md](https://github.com/WindChenhy/zilt/blob/main/SECURITY.md) — security policy

## 5. Help Translate This Website

This site is built with VitePress and hosted on GitHub Pages. All sources live in `website/` in the repository.

- Click **Edit this page on GitHub** at the bottom of any page to improve a translation or fix a typo.
- **Completing translations for partially translated locales**: the advanced pages in `ko`, `es`, `fr`, `de`, `pt`, `ru` and `id` already exist as English-original files with a localized notice banner and `i18nFallback: true` in their frontmatter. Edit `website/<locale>/guide/<slug>.md` directly, translate the body (keep code blocks unchanged), and delete the notice banner and the `i18nFallback: true` line. The sidebar automatically drops its `(English)` badge — no config file changes needed.
- Once merged to `main`, GitHub Actions automatically rebuilds and publishes to GitHub Pages within ~30 seconds.
