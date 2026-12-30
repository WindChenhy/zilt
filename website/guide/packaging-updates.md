# 打包、签名与自动更新

Zilt 把打包脚本、安装包元数据生成与差分更新工具链直接做进了构建与 CLI 工具中，不需要额外安装第三方打包框架。

## 1. 各平台打包格式

在应用项目根目录运行 `zig build pack`（或按项目 README 的打包命令）：

| 平台 | 产出格式 | 说明 |
|---|---|---|
| Windows | NSIS `-setup.exe`、`zip` 便携包 | 支持自定义图标、文件关联与卸载器 |
| macOS | Universal `.app` + `.dmg`（x86_64 + arm64 双架构）、MAS `.pkg` | `lipo` 合并双 slice；支持 entitlements 配置与 `notarytool` 公证脚本 |
| Linux | `.deb`、`.rpm`、AppImage / `.squashfs`、Flatpak manifest、AUR `PKGBUILD` | 默认面向 GTK4 / WebKitGTK 6.0 |

## 2. 代码签名与公证（如实说明）

### 使用你自己的证书签名

- **Windows**：通过仓库发布流水线的 secrets（或本地签名参数）配置代码签名证书；未配置时产物为未签名状态。
- **macOS**：设置 `ZILT_MACOS_CODESIGN_IDENTITY`（Developer ID Application 证书名）后，生成的 `codesign.sh` 会用该身份签名 `.app`；未配置或环境变量为空字符串时自动回落到 **ad-hoc 签名（`-`）**。公证通过 `APPLE_ID` 等环境变量驱动 `notarytool` 脚本。
- **MAS pkg**：需要 Apple Distribution / Mac App Distribution 安装器证书身份，与 Developer ID 分开配置。

### 当前官方 Release v1.0.1 的签名状态

Zilt 官方仓库当前**未配置商业签名 secrets**，因此官方 Release v1.0.1 的附件状态为：

- Windows `setup.exe`：未签名，首次运行可能触发 SmartScreen 提示（可点击「更多信息 → 仍要运行」）。
- macOS `.dmg` / `.pkg`：内部 `.app` 做了 ad-hoc codesign，但**未用 Developer ID 签名、未公证**，首次打开可能被 Gatekeeper 拦截（可在「系统设置 → 隐私与安全性」选择「仍要打开」，或右键打开）。
- 所有官方 Release 附件均附带 `SHA256SUMS.txt` 与 `release-manifest.json`，强烈建议用户下载后核对哈希：

```bash
# macOS / Linux
shasum -a 256 -c SHA256SUMS.txt

# Windows PowerShell 单个文件核对
(Get-FileHash .\zilt-1.0.1-setup.exe -Algorithm SHA256).Hash.ToLower()
```

## 3. 自动更新与差分回滚

Zilt 更新器的核心能力：

1. **ed25519 签名验证 + SHA-256 完整性校验**：补丁或安装包在应用前必须通过密码学校验。
2. **二进制差分更新**：基于 `bsdiff` 类二进制补丁生成与应用。Windows / Linux 支持差分更新 + 健康检查回滚；macOS 裸可执行文件差分已支持，**`.app` 整束更新采用全量 staging**（因为整束签名无法做局部差分替换）。
3. **健康检查与自动回滚**：新版本首次启动需通过健康确认；若启动异常退出或失败，自动回滚到上一个可用版本。
4. **自动重启（`auto_restart`）**：macOS 上通过分离的重启 helper 进程等待旧进程退出后拉起新二进制；非零退出时执行 staged 回滚。
5. **免费分发后端**：更新源可以直接指向 **GitHub Releases**（静态 JSON manifest + Release 附件 URL），用户用 Zilt 开发的应用无需自建更新服务器。

更详细的流水线组成、签名密钥矩阵与验收记录请参考仓库中的 [RELEASE_PIPELINE.md](https://github.com/WindChenhy/zilt/blob/main/docs/RELEASE_PIPELINE.md)。
