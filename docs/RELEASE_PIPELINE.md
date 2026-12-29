# Zilt 发布流水线与签名配置（v1.0.1 起）

> 适用：`v*` tag 触发的 Release 流水线（`.github/workflows/ci.yml` 的 `macos-release` / `package` / `linux-test` / `linux-arm64` / `release` 作业）。
> 原则：**未配置凭据时必须如实标记 `unsigned` / `not_configured`**，严禁把未签名产物写成已签名；`--require-signed` 作为严格门禁按需启用。

## 1. 流程总览

```
push tag vX.Y.Z
  ├─ test (Windows)        → 单测/冒烟 + release-assets / release-signing 单测
  ├─ linux-test (GTK4)     → 打包 deb/rpm/AppImage/squashfs/flatpak + （有 secrets 时）GPG 签名 deb/rpm
  ├─ linux-arm64 (QEMU)    → arm64 产物（环境不足时 SKIP）
  ├─ macos-release (macos-15-intel；脚本显式交叉构建 arm64+x86_64 slice 后 lipo) → Universal .app + DMG（有证书时 Developer ID 签名 + notarytool 公证）
  │                             + MAS pkg（有 MAS identity 时签名）
  ├─ package (Windows)     → NSIS setup.exe + 便携 zip
  └─ release (windows-latest, needs 上述全部)
       1. 下载 artifacts 到 dist/release-input/{windows,linux-x64,linux-arm64,macos}
       2. 有 WINDOWS_CERTIFICATE_BASE64 时构建并运行 zilt-sign（Authenticode RFC3161）
       3. scripts/release-signing.mjs 按 secrets 存在性解析签名/公证状态
       4. scripts/release-assets.mjs stage --require-platforms windows,linux,macos
          → 规范命名资产 + SHA256SUMS.txt + release-manifest.json（含 signing 状态与 fully_signed）
       5. scripts/release-assets.mjs verify
       6. softprops/action-gh-release 发布 dist/release/*（资产 + 清单 + 校验和）
       7. scripts/release-signing.mjs summary 把签名/公证状态表追加到 Release 说明
```

本地/CI 可复验产物：

```bash
node scripts/release-assets.mjs verify --out <解压后的 release 目录>
```

## 2. 签名与公证 secrets

| Secret | 用途 | 缺失时的如实状态 |
|---|---|---|
| `WINDOWS_CERTIFICATE_BASE64` + `WINDOWS_CERTIFICATE_PASSWORD` | Windows Authenticode（`zilt-sign`，RFC3161 时间戳） | `windows=unsigned` |
| `MACOS_CERTIFICATE_P12` + `MACOS_CERTIFICATE_PASSWORD` + `ZILT_MACOS_IDENTITY` | macOS Developer ID Application codesign（hardened runtime + entitlements） | `macos=unsigned` |
| `APPLE_ID` + `APPLE_APP_PASSWORD` + `APPLE_TEAM_ID` | Apple `notarytool submit --wait` + `stapler` 公证 DMG | `macos_notarized=not_configured`（有 Apple 凭据但无证书时为 `no`） |
| `MACOS_MAS_APP_IDENTITY` + `MACOS_MAS_INSTALLER_IDENTITY` | MAS pkg 签名（App Store 提交用；不参与 DMG 平台状态判定） | MAS pkg 未签名（结构校验仍执行） |
| `LINUX_GPG_PRIVATE_KEY` + `LINUX_GPG_KEY_ID` | Linux GPG：x64 `.deb` 追加 `_gpgorigin`、`.rpm` `rpmsign --addsign`（`scripts/linux/sign-release-packages.sh`） | `linux=unsigned` |

说明：
- `linux=signed` 指 **x64 deb / rpm 已 GPG 签名并校验**；`AppImage` / `squashfs` / arm64 产物不在 GPG 签名范围内（manifest 仍列出其哈希）。
- `macos_notarized=yes` 仅当证书与 Apple 公证凭据同时配置且 `bundle.sh` 内 `notarize.sh` 成功（失败会使 `macos-release` 失败，不会进入发布）。
- `--require-signed` 要求所有实际存在平台满足：Windows `signed`、macOS `signed` + `notarized=yes`、Linux `signed`；否则 `stage` 以 `NotFullySigned` 失败。

## 3. 严格门禁开关

- 手动触发（`workflow_dispatch`）：勾选 `require_signed`；
- 或配置仓库变量 `ZILT_REQUIRE_SIGNED=true`，让所有 tag 发布强制全平台签名/公证齐全。

两者任一为真时，`release` 作业的 `stage` 步骤追加 `--require-signed`。

## 4. 本地验证脚本

```bash
node scripts/test-release-assets.mjs   # 清单 / 校验和 / 篡改检测 / 签名三态
node scripts/test-release-signing.mjs  # 签名状态解析 / flag 输出 / 摘要 / --require-signed 联动
```

两个脚本在 Windows `test` 与 Linux GTK4 `linux-test` 作业中随 CI 运行。
