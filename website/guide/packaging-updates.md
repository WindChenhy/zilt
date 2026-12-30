# 打包、签名与自动更新实战

Zilt 把打包脚本、安装包元数据生成、密钥生成、差分包制作和更新验签/回滚直接做进了仓库的构建与工具链，不需要再配 electron-builder / Tauri bundler 之类的重型外部工具。

## 1. 打包命令与目标选择

| 命令 | 适用平台与产物 | 说明 |
|---|---|---|
| `zig build bundle` | Windows：产出 `zip` 便携包 + NSIS `setup.exe` 安装器 | Windows 本地快速打包常用入口 |
| `zig build pack` | 跨平台打包编排：`ZILT_PACK_TARGET` 可选 `msi` / `macos` / `appimage` / `deb` / `rpm` / `sign` | Linux 生成 `.deb`/`.rpm`/AppImage；macOS 走 `.app` + DMG 脚本编排 |
| `bash scripts/macos/bundle.sh` | macOS：Universal `.app`（x86_64 + arm64 双 slice）+ `.dmg` | 显式交叉构建两个 slice 后 `lipo -create`，不依赖 runner 宿主架构 |
| `bash scripts/macos/bundle-mas.sh` | macOS：Mac App Store `.pkg` | 需要 MAS 专用证书配置 |

打包输出目录可用环境变量 `ZILT_PACK_OUT` 覆盖（默认写到 `.zilt-out/` 下，各脚本头部注释有写具体目录）。

### 图标、随包资源与外部二进制（sidecar）

都在 `src/project.zig` 里声明（详见 [快速开始：配置文件都在哪](/guide/getting-started)）：

- **图标**：先用 CLI 把 PNG 转成多尺寸 `.ico`（避免 Windows 任务栏/安装器图标模糊），再把路径填到 `project.zig` 的 `pub const icon`：
  ```sh
  zilt icon assets/logo.png -o frontend/app.ico --sizes 16,32,48,256
  ```
- **resources**：目录整树复制、文件原样复制，随安装器分发到 `<安装目录>/resources/...`。
- **external_bin**：把外部命令行工具（如 `ffmpeg`）按 `<项目根>/bin/<name>-<target-triple>[.exe]` 命名放入 `bin/`（triple 如 `x86_64-windows-gnu`、`x86_64-linux-gnu`），并把名字加进 `external_bin` 数组。打包后它落在主程序 `exe` 旁边，用 `window.zilt.process.spawn({ id, argv: ['绝对路径', ...] })` 调用（配合 `shell:` ACL）。

## 2. 代码签名与公证（如实说明当前状态）

### 使用你自己的证书

- **Windows**：通过 CI secrets 或本地签名步骤配置签名证书。未配置时生成的 `setup.exe` 为未签名状态，用户首次运行可能看到 SmartScreen 提示（需手动点「更多信息 → 仍要运行」）。
- **macOS**：设置 `ZILT_MACOS_CODESIGN_IDENTITY` 为你的 `Developer ID Application: ...` 证书名，`codesign.sh` 就会用它签 `.app`；**未配置或环境变量为空字符串时自动回退到 ad-hoc 签名（`-`）**。公证通过 `notarize.sh` 读取 `APPLE_ID` 等变量调用 `xcrun notarytool`。
- **MAS `.pkg`**：需要 Apple Distribution / Mac App Distribution 安装器证书身份，与 Developer ID 分开配置。

### Zilt 官方 Release v1.0.1 的签名状态

官方仓库目前**未配置商业签名证书 secrets**，因此官方 Release 的附件状态为：

- Windows `setup.exe`：**未签名**（可能触发 SmartScreen）。
- macOS `.dmg` / `.pkg`：内部 `.app` 做了 ad-hoc codesign，但**未用 Developer ID 签名、未公证**（Gatekeeper 拦截时右键打开，或「系统设置 → 隐私与安全性 → 仍要打开」）。
- 所有官方 Release 附件附带 `SHA256SUMS.txt` 与 `release-manifest.json`。给用户的首屏下载指引应包含哈希核对：

```bash
# macOS / Linux 一键核对全部附件
shasum -a 256 -c SHA256SUMS.txt

# Windows PowerShell 核对单个文件
(Get-FileHash .\zilt-1.0.1-setup.exe -Algorithm SHA256).Hash.ToLower()
```

## 3. 自动更新器：`Config.update` 配置

Zilt 更新器支持**全量包 + 二进制差分包（patch）**，所有更新包都经过 **ed25519 签名验证 + SHA-256 哈希复核**，并支持健康检查失败自动回滚。

在 `src/main.zig` 的 `Config` 中配置 `update`：

```zig
.update = .{
    .manifest_url = "https://updates.example.com/myapp/stable.json", // 普通模式：直接指向 JSON 清单
    .public_key_hex = "<64 个十六进制字符的公钥>",                    // 32 字节公钥 hex（由 zilt-keygen 生成）
    .current_version = "1.0.0",                         // 当前应用版本字符串（用于版本比较），每次发版同步更新
    .exe_name = "my-app.exe",                     // 更新包内 exe 文件名（Windows 更新可执行程序用）
    .auto_restart = false,                        // false：暂存完成后发 updateStaged 事件，由你决定何时重启
    .channel = "stable",                          // 'stable' | 'beta'；beta 通道同时接受 stable 清单！
    .github_repo = "my-org/my-app",               // 可选：启用 GitHub Releases provider
    .check_interval_min = 60,                     // 可选：周期后台检查间隔（分钟）；null = 仅启动时检查一次
},
```

### 两种清单来源模式

1. **普通静态 URL 模式**：`manifest_url` 指向一个 JSON 文件，内容结构如下（字段与更新器解析一致）：
   ```json
   {
     "version": "1.2.0",
     "notes": "修复若干问题，提升启动速度",
     "pub_date": "2026-12-30T12:00:00Z",
     "url": "https://updates.example.com/myapp-1.2.0.bin",
     "sha256": "<安装包 sha256 hex>",
     "signature": "<ed25519 签名 hex>"
   }
   ```
2. **GitHub Releases 模式（零服务器推荐）**：设置 `github_repo = "owner/repo"` 后，更新器 `check` 会先请求 GitHub 的 `releases/latest` 接口，读取并解析 Release 附件中名为 **`zilt-manifest.json`** 的资产作为实际清单 URL（`manifest_url` 此时作为回退）。这样你每次发版只需把打包好的 `zilt-manifest.json` 和更新包上传到 GitHub Release 即可，**不需要自己买服务器**。
   - 用户选择「跳过此版本」的版本号会记录在 `skipped.json`。
   - `channel` 为 `"beta"` 时同时接受 stable 和 beta 通道的更新。

## 4. 前端更新 UI 完整代码（带进度与失败提示）

更新流程在后台异步推进，各阶段通过事件通知前端（以下事件名均来自框架后端源码）：

| 事件名 | Payload | 时机 |
|---|---|---|
| `updateInfo` | `{ version, notes }` | 检测到新版本、开始下载前 |
| `updateStaged` | `{ version }` | 下载、验签并**暂存成功**（尚未重启生效） |
| `updaterFailed` | `{ stage, err }` | 更新失败；`stage` 为 `"check"` / `"download"` / `"stage"`，`err` 为具体错误原因 |

完整前端交互示例（假设 `auto_restart = false`）：

先在 `src/commands.zig` 加一个「立即重启应用更新」的命令给前端调：

```zig
pub fn applyUpdateNow(ctx: zilt.Context, args: struct {}) void {
    _ = args;
    ctx.restartToApply(); // 切换到已 staged 的新版本并重启
}
```

前端监听与触发：

```js
let pendingVersion = null;

window.zilt.on('updateInfo', (m) => {
  pendingVersion = m.version;
  // 在这里弹出你的非阻塞 UI 提示：「发现新版本 1.2.0：…，正在后台下载」
  console.log('发现新版本：', m.version, m.notes);
});

window.zilt.on('updateStaged', (m) => {
  // 下载验签完成并已就绪：弹确认框让用户选择立即重启还是稍后
  const btn = document.querySelector('#restart-to-update-btn');
  if (btn) {
    btn.style.display = 'block';
    btn.textContent = `重启以升级到 v${m.version}`;
    btn.onclick = () => window.zilt.invoke('applyUpdateNow', {});
  }
});

window.zilt.on('updaterFailed', (e) => {
  console.error(`更新在 ${e.stage} 阶段失败：`, e.err);
  // 如为网络原因可稍后用 window.zilt.updater.check() 手动重试
});

// 手动检查更新（例如「设置 → 关于 → 检查更新」按钮）
document.querySelector('#check-update-btn')?.addEventListener('click', async () => {
  await window.zilt.updater.check();
});

// 查询当前更新器配置与状态
const info = await window.zilt.updater.info();
```

### 差分补丁、签名与回滚机制

- **差分生成与应用**：差分包使用框架自研补丁格式（`zilt.patch`），小版本二进制变更补丁可以远小于整包。Windows / Linux 支持差分更新 + 健康检查回滚；macOS 支持**裸可执行文件差分**，但**整个 `.app` 包更新采用全量 staging**（因为 macOS 对整个 bundle 做签名，不能局部替换文件而不破坏签名）。
- **暂存与回滚**：更新先下载/应用到 staged 暂存区，验证无误才切换；`auto_restart` 下 macOS 会分离一个重启 helper 进程，等旧进程退出后拉起新二进制，若新进程异常退出（非 0）则执行回滚恢复旧版本。
- **运行时手动重启**：除 `ctx.restartToApply()` 外，前端也可调用 `window.zilt.app.restart()` 重启整个应用（普通重启，不走版本切换）。

## 5. 发布方如何生成密钥、签名和差分包

框架 `zig build` 在 Windows / Linux 分支会安装三个命令行工具到 `zig-out/bin/`：

| 工具 | 用法（源码中验证的接口） |
|---|---|
| `zilt-keygen` | 直接运行，向 stdout 输出两行：`PUBLIC_KEY_HEX=<64hex>` 和 `SECRET_KEY_HEX=<64hex>`。公钥填进 `Config.update.public_key_hex`，**私钥务必离线保密保存** |
| `zilt-sign` | 通过环境变量传参：`ZILT_SIGN_FILE=<待签名文件路径>`、`ZILT_SIGN_KEY=<64hex 私钥>`，运行后输出 ed25519 签名 hex（写入清单 `signature` 字段） |
| `zilt-diff`（或在框架根 `zig build diff`） | 通过环境变量传参：`ZILT_DIFF_OLD=<旧二进制>`、`ZILT_DIFF_NEW=<新二进制>`、`ZILT_DIFF_OUT=<输出补丁路径>`，生成二进制差分补丁 |

```bash
# 生成一对密钥
./zig-out/bin/zilt-keygen

# 给打包产物签名
ZILT_SIGN_FILE=./dist/my-app.bin ZILT_SIGN_KEY=<私钥hex> ./zig-out/bin/zilt-sign

# 生成旧版→新版的差分补丁
ZILT_DIFF_OLD=./old/my-app.bin ZILT_DIFF_NEW=./new/my-app.bin ZILT_DIFF_OUT=./patches/1.1.0-to-1.2.0.patch ./zig-out/bin/zilt-diff
```

CI 自动化发布（签名校验、Release 资产聚合、`SHA256SUMS` / `release-manifest.json` 生成）可以直接参考框架仓库现成的 [`scripts/release-signing.mjs`](https://github.com/WindChenhy/zilt/blob/main/scripts/release-signing.mjs)、[`scripts/release-assets.mjs`](https://github.com/WindChenhy/zilt/blob/main/scripts/release-assets.mjs) 与 [`docs/RELEASE_PIPELINE.md`](https://github.com/WindChenhy/zilt/blob/main/docs/RELEASE_PIPELINE.md)。Zilt 框架自己就是用这套流水线发 GitHub Release 的。

## 6. 更新 CLI 工具本身：`zilt self-update`

连 `zilt` CLI 自己都支持走同一套 ed25519 验签 + 原子替换（保留 `.zilt-old` 备份）的更新机制：

```sh
zilt self-update --manifest https://example.com/zilt-cli.json --pubkey <64hex公钥> \
  [--github owner/repo] [--channel stable|beta] [--exe-name <name>]
```
