---
i18nFallback: true
---

# Packaging, Signing & Updates

::: info Übersetzung ausstehend
Diese Seite wurde noch nicht ins Deutsche übersetzt: **Der folgende Text ist das englische Original**. Du kannst die Übersetzung direkt über den Button „Diese Seite auf GitHub bearbeiten“ unten auf der Seite unterstützen. Entferne nach der Übersetzung diesen Hinweis sowie `i18nFallback: true` aus dem Frontmatter.
:::

Zilt integrates bundlers, installer metadata generation, and delta-update tooling directly into its build and CLI tools — no external packaging framework required.

## 1. Supported Package Formats

Run `zig build pack` in your project root (or follow your template's packaging scripts):

| Platform | Formats | Notes |
|---|---|---|
| Windows | NSIS `-setup.exe`, portable `zip` | Custom icons, file associations, uninstaller |
| macOS | Universal `.app` + `.dmg` (x86_64 + arm64), MAS `.pkg` | `lipo` merges both slices; entitlements and `notarytool` scripts included |
| Linux | `.deb`, `.rpm`, AppImage / `.squashfs`, Flatpak manifest, AUR `PKGBUILD` | Targets GTK4 / WebKitGTK 6.0 by default |

## 2. Code Signing & Notarization

### With your own certificates

- **Windows**: configure signing certificates via release secrets (or local signing flags). Without them, Windows binaries are unsigned.
- **macOS**: set `ZILT_MACOS_CODESIGN_IDENTITY` to your Developer ID Application identity, and `codesign.sh` will sign the `.app` with it. When unset or empty, it **falls back to ad-hoc signing (`-`)**. Notarization runs through `notarytool` driven by `APPLE_ID` and related environment variables.
- **MAS pkg**: requires a separate Apple Distribution / Mac App Distribution installer certificate identity.

### Status of official Zilt Release v1.0.1 artifacts

The official Zilt repository currently **has no commercial code-signing secrets configured**, so official Release v1.0.1 binaries are:

- **Windows `setup.exe`**: unsigned — SmartScreen may warn on first run ("More info → Run anyway").
- **macOS `.dmg` / `.pkg`**: inner `.app` is ad-hoc codesigned, but **not Developer ID signed and not notarized** — Gatekeeper may block opening (right-click → Open, or System Settings → Privacy & Security → Open Anyway).
- Every official Release ships `SHA256SUMS.txt` and `release-manifest.json` so users can verify integrity:

```bash
# macOS / Linux
shasum -a 256 -c SHA256SUMS.txt

# Windows PowerShell
(Get-FileHash .\zilt-1.0.1-setup.exe -Algorithm SHA256).Hash.ToLower()
```

## 3. Auto-Updates & Delta Rollback

Key updater features:

1. **ed25519 signature + SHA-256 verification**: no patch or package is applied before passing cryptographic verification.
2. **Binary delta updates**: `bsdiff`-style binary patches. Windows and Linux support delta updates with health-check rollback. macOS supports bare-binary delta patches, but **full `.app` bundle updates use full-bundle staging** (whole-bundle code signing prevents partial patching).
3. **Health check & automatic rollback**: first launch of a new version must pass a health confirmation; abnormal exit rolls back to the previous working version.
4. **Auto-restart (`auto_restart`)**: on macOS a detached helper waits for the old process to exit before launching the new binary, rolling back staged files on non-zero failure.
5. **Zero-cost hosting with GitHub Releases**: your update feed can point directly to GitHub Releases (a static JSON manifest + Release asset URLs), so apps built with Zilt can ship updates **without running any server**.

See [RELEASE_PIPELINE.md](https://github.com/WindChenhy/zilt/blob/main/docs/RELEASE_PIPELINE.md) for pipeline layout, signing key matrix, and release verification records.
