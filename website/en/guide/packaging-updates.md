# Packaging, Signing & Auto-Updates in Practice

Zilt includes packagers, installer metadata generation, key generation, binary delta builders, and a verifying updater with rollback right in its build/CLI tooling — no external bundler framework needed.

## 1. Packaging Commands & Targets

| Command | Platform & outputs | Notes |
|---|---|---|
| `zig build bundle` | Windows: `zip` portable package + NSIS `setup.exe` | Fastest local Windows packaging entry point |
| `zig build pack` | Multi-platform orchestration: `ZILT_PACK_TARGET` = `msi` / `macos` / `appimage` / `deb` / `rpm` / `sign` | Linux `.deb`/`.rpm`/AppImage; macOS `.app` + DMG scripts |
| `bash scripts/macos/bundle.sh` | macOS: Universal `.app` (x86_64 + arm64) + `.dmg` | Explicitly cross-builds both slices then `lipo -create` — host-arch independent |
| `bash scripts/macos/bundle-mas.sh` | macOS: Mac App Store `.pkg` | Requires MAS certificate configuration |

Override output directory via `ZILT_PACK_OUT` (defaults under `.zilt-out/` — see script headers).

### Icons, Resources & Sidecar Binaries

Declared in `project.zig` (see [Getting Started](/en/guide/getting-started)):

- **Icon**: convert a PNG into a multi-resolution `.ico` so taskbar and installer icons stay crisp, and set `pub const icon`:
  ```sh
  zilt icon assets/logo.png -o frontend/app.ico --sizes 16,32,48,256
  ```
- **`resources`**: directories are copied as trees, files as files, into `<install-dir>/resources/...`.
- **`external_bin`**: name external CLI binaries `bin/<name>-<target-triple>[.exe]` under your project root (triples like `x86_64-windows-gnu`, `x86_64-linux-gnu`) and list their names in `external_bin`. They get placed next to your main executable — invoke them via `window.zilt.process.spawn({ id, argv: [absPath, ...] })` with a `shell:` ACL scope.

## 2. Code Signing & Notarization

### With Your Own Certificates

- **Windows**: configure signing certs via release secrets or local signing steps. Without them, `setup.exe` is unsigned (SmartScreen warning on first run).
- **macOS**: set `ZILT_MACOS_CODESIGN_IDENTITY` to your `Developer ID Application: ...` identity and `codesign.sh` signs `.app` with it. **When unset or empty string, it falls back to ad-hoc signing (`-`)**. Notarization runs via `notarize.sh` calling `xcrun notarytool` using `APPLE_ID` etc.
- **MAS `.pkg`**: needs an Apple Distribution / Mac App Distribution installer identity (separate from Developer ID).

### Official Zilt Release v1.0.1 Signing Status (Honest Disclosure)

The official repository currently **has no commercial signing secrets configured**:

- Windows `setup.exe`: **unsigned** (may trigger SmartScreen).
- macOS `.dmg` / `.pkg`: inner `.app` has ad-hoc codesign, but is **not Developer ID signed and not notarized** (right-click → Open, or System Settings → Privacy & Security → Open Anyway).
- Every official Release includes `SHA256SUMS.txt` and `release-manifest.json`. Encourage users to verify downloads:

```bash
# macOS / Linux
shasum -a 256 -c SHA256SUMS.txt

# Windows PowerShell
(Get-FileHash .\zilt-1.0.1-setup.exe -Algorithm SHA256).Hash.ToLower()
```

## 3. Auto-Updater Configuration (`Config.update`)

Zilt's updater supports **full installers and binary delta patches**, verifying every update with **ed25519 signatures + SHA-256 hashes**, with health-check rollback.

```zig
.update = .{
    .manifest_url = "https://updates.example.com/myapp/stable.json", // Static manifest URL (fallback in GitHub mode)
    .public_key_hex = "<64 hex chars>",           // 32-byte ed25519 public key hex from zilt-keygen
    .current_version = "1.0.0",                   // Current app version for comparison
    .exe_name = "my-app.exe",                     // Executable filename inside update package
    .auto_restart = false,                        // false: emits updateStaged so you choose when to restart
    .channel = "stable",                          // 'stable' | 'beta' — beta also accepts stable manifests!
    .github_repo = "my-org/my-app",               // Optional: GitHub Releases provider
    .check_interval_min = 60,                     // Optional periodic background check (minutes); null = startup only
},
```

### Two Manifest Source Modes

1. **Static manifest URL (`manifest_url`)** — a JSON document with this exact schema:
   ```json
   {
     "version": "1.2.0",
     "notes": "Bug fixes and startup performance improvements",
     "pub_date": "2026-12-30T12:00:00Z",
     "url": "https://updates.example.com/myapp-1.2.0.bin",
     "sha256": "<package sha256 hex>",
     "signature": "<ed25519 signature hex>"
   }
   ```
2. **GitHub Releases provider (`github_repo`)** — set `github_repo = "owner/repo"`. On `check`, the updater fetches `releases/latest` from GitHub, finds the **`zilt-manifest.json`** release asset, and uses it as the manifest (`manifest_url` is used as fallback). Just upload your `zilt-manifest.json` and update packages to your GitHub Release — **zero server cost**.
   - Versions skipped by the user are recorded in `skipped.json`.
   - `channel = "beta"` accepts both beta and stable channel manifests.

## 4. Complete Frontend Update UI Example

The updater runs asynchronously and emits lifecycle events (exact names from backend source):

| Event | Payload | When |
|---|---|---|
| `updateInfo` | `{ version, notes }` | New version found, before download |
| `updateStaged` | `{ version }` | Downloaded, signature/hash verified, and **staged successfully** (not active until restart) |
| `updaterFailed` | `{ stage, err }` | Update failed at stage `"check"` / `"download"` / `"stage"`; `err` is the reason |

With `auto_restart = false`, add a small Zig command so users can click a button to restart into the new version:

```zig
// src/commands.zig
pub fn applyUpdateNow(ctx: zilt.Context, args: struct {}) void {
    _ = args;
    ctx.restartToApply(); // Switches to the staged version and restarts
}
```

Frontend logic:

```js
window.zilt.on('updateInfo', (m) => {
  console.log('New version found:', m.version, m.notes);
  // Show your non-blocking toast / banner: "Downloading v1.2.0 in background..."
});

window.zilt.on('updateStaged', (m) => {
  // Ready to apply: show a restart button
  const btn = document.querySelector('#restart-to-update-btn');
  if (btn) {
    btn.style.display = 'block';
    btn.textContent = `Restart to update to v${m.version}`;
    btn.onclick = () => window.zilt.invoke('applyUpdateNow', {});
  }
});

window.zilt.on('updaterFailed', (e) => {
  console.error(`Updater failed at stage ${e.stage}:`, e.err);
});

// Manual "Check for updates" button in your About page
document.querySelector('#check-update-btn')?.addEventListener('click', async () => {
  await window.zilt.updater.check();
});

// Inspect updater configuration/status
const info = await window.zilt.updater.info();
```

### Delta Patches, Staging & Rollback Details

- **Binary deltas**: generated with Zilt's patch format (`zilt.patch`), often much smaller than full packages. Windows/Linux support delta updates with health-check rollback. macOS supports **bare-binary delta** patches, but **whole `.app` bundle updates use full-bundle staging** (macOS signs the entire bundle, preventing piecemeal replacement).
- **Rollback safety**: updates apply to a staging area first and only switch after verification. On macOS with `auto_restart`, a detached restart helper waits for the old process to exit, launches the new binary, and rolls back staged files on non-zero failure.
- Plain app restart (not version switch): `window.zilt.app.restart()`.

## 5. Publisher Tools: Keys, Signing & Delta Generation

On Windows/Linux framework builds, `zig build` installs three utilities into `zig-out/bin/`:

| Tool | Verified interface (from source) |
|---|---|
| `zilt-keygen` | Run directly — prints `PUBLIC_KEY_HEX=<64hex>` and `SECRET_KEY_HEX=<64hex>`. Put public key in `Config.update.public_key_hex`; **keep secret key offline and private** |
| `zilt-sign` | Env vars: `ZILT_SIGN_FILE=<file-to-sign>`, `ZILT_SIGN_KEY=<64hex-secret-key>` — outputs ed25519 signature hex for the manifest's `signature` field |
| `zilt-diff` (or `zig build diff` in framework repo) | Env vars: `ZILT_DIFF_OLD=<old-binary>`, `ZILT_DIFF_NEW=<new-binary>`, `ZILT_DIFF_OUT=<patch-out-path>` — builds a binary delta patch |

```bash
./zig-out/bin/zilt-keygen

ZILT_SIGN_FILE=./dist/my-app.bin ZILT_SIGN_KEY=<secret-hex> ./zig-out/bin/zilt-sign

ZILT_DIFF_OLD=./old/my-app.bin ZILT_DIFF_NEW=./new/my-app.bin ZILT_DIFF_OUT=./patches/1.1.0-to-1.2.0.patch ./zig-out/bin/zilt-diff
```

For fully automated CI publishing (asset verification, `SHA256SUMS.txt` / `release-manifest.json` generation, signing checks), reuse patterns from Zilt's own release scripts: [`scripts/release-signing.mjs`](https://github.com/WindChenhy/zilt/blob/main/scripts/release-signing.mjs), [`scripts/release-assets.mjs`](https://github.com/WindChenhy/zilt/blob/main/scripts/release-assets.mjs) and [`docs/RELEASE_PIPELINE.md`](https://github.com/WindChenhy/zilt/blob/main/docs/RELEASE_PIPELINE.md).

## 6. Self-Updating the `zilt` CLI Itself

The CLI can update itself using the same ed25519 verification + atomic replacement machinery (with a `.zilt-old` backup):

```sh
zilt self-update --manifest https://example.com/zilt-cli.json --pubkey <64hex-public-key> \
  [--github owner/repo] [--channel stable|beta] [--exe-name <name>]
```
