# Zilt 1.0 API 冻结清单（v0.11.6）

> 目标版本：**1.0.0**；冻结清单编制：2026-12-16（v0.11.6 治理切片）。
> 策略与变更流程见 [GOVERNANCE.md](GOVERNANCE.md)；弃用窗口见 [DEPRECATIONS.md](DEPRECATIONS.md)；
> 安全与 CVE 流程见 [SECURITY.md](../SECURITY.md)。

## 1. 冻结语义

- **1.0.0 起冻结以下公开面**：现有条目在 1.x 内**不删除、不重命名、不改变参数/返回/错误语义**。
- **追加式扩展**在 minor 允许（SemVer）：新增能力/命令/API 必须同 PR 更新
  `src/zilt/governance.zig`、本清单及（能力项时）`src/zilt/platform/interface.zig` 与能力矩阵文档；
  `zig build check-governance` / `check-docs` 漂移即红。
- **删除 / 改名 / 破坏性语义变更**只能走 major（2.0.0），并按弃用策略提前 ≥2 个 minor 宣告。
- 非冻结面：内部模块实现、私有无前缀符号、日志文本、生成绑定文件内部结构、CI 脚本。

## 2. 能力枚举（77 项）

唯一来源：`src/zilt/platform/interface.zig` 的 `Capability` 枚举；五平台清单与矩阵计数由
`zig build check-docs` 锁定（Windows 63 / Linux 55 / macOS 51 / iOS 30 / Android 28）。

`window`, `multi_window`, `window_state`, `window_transparency`, `titlebar_overlay`,
`per_window_proxy`, `per_window_user_agent`, `webview_eval`, `devtools`, `downloads`,
`data_partition`, `child_webview`, `screenshot`, `cdp`, `find_in_page`, `asset_server`,
`custom_protocol`, `csp`, `ipc_events`, `ipc_stream`, `capability_acl`, `fs_scopes`,
`fs_watch`, `sql`, `store`, `http`, `websocket`, `tray`, `menu`, `notification`, `clipboard`,
`drag_drop`, `dialog`, `autostart`, `deep_link`, `single_instance`, `global_hotkey`, `shell`,
`sysinfo`, `theme`, `updater`, `headless`, `mcp`, `webdriver`, `packaging`, `taskbar`,
`window_material`, `pe_resources`, `authenticode`, `msix`, `real_scheme`, `incognito`,
`background_throttling`, `profile_settings`, `monitor_current`, `power_events`, `window_mask`,
`hide_on_focus_lost`, `window_key_bindings`, `resize_dragging`, `prevent_overflow`,
`tray_attach_window`, `binary_ipc`, `mobile`, `share`, `haptics`, `safe_area`, `orientation`,
`mobile_lifecycle`, `picker`, `mobile_plugins`, `geolocation`, `biometrics`, `native_plugins`,
`barcode`, `nfc`, `push`,

## 3. 运行时 `window.zilt` 顶层公开面（46 项）

`version`, `invoke`, `emit`, `on`, `startDragging`, `wml`, `commands`, `window`, `app`, `eval`,
`webview`, `clipboard`, `drag`, `mobile`, `barcode`, `nfc`, `push`, `nativePlugins`,
`notification`, `menu`, `tray`, `hotkey`, `taskbar`, `system`, `shell`, `autostart`,
`appearance`, `store`, `acl`, `updater`, `channel`, `fs`, `path`, `log`, `opener`,
`windowState`, `plugins`, `services`, `http`, `ws`, `webviews`, `dialog`, `process`, `sql`,
`binary`, `inspector`,

客户端子面（`webview.*` / `window.*` / `plugins.*` / `mobile.*` 等子对象的方法）沿用同一冻结语义：
已有方法不删除/不改名/不改既有参数语义；新增方法按 minor 追加。v0.11.5 的 `commands.metadata()` 与
`inspector`（`open/close/active/report/inspect/pick`）纳入冻结面。

## 4. CLI 顶层子命令（14 项）

`version`, `doctor`, `info`, `shot`, `build`, `mcp`, `icon`, `npm-pack`, `new`, `upgrade`,
`plugin`, `mobile`, `self-update`, `help`,

别名 `--version` / `-v` / `--help` / `-h` 与子命令参数属于同一冻结语义（原参数不破坏；
只允许新增可选参数）。`shot`（v0.11.5）当前 Windows 实装，其他平台行为（明确非 0 退出）同样冻结。

## 5. WML 声明式绑定属性（6 项）

`data-zilt-wml`, `data-zilt-event`, `data-zilt-window`, `data-zilt-target-window`,
`data-zilt-openurl`, `data-zilt-confirm`,

行为规格见 [WML.md](WML.md)：属性名、动作枚举与事件载荷字段不变，新增动作/属性按 minor 追加。

## 6. 插件 v2 契约

- **manifest v2 顶层字段（10）**：`name`, `version`, `description`, `platforms`, `entry`, `provides`, `subscribes`,
`permissions`, `sandbox`, `contributes`,
- **v1.x 纯追加可选字段（不改动上述 10 项冻结语义）**：顶层可选 `platformSupport`（五端支持矩阵
  `windows`/`macos`/`linux`/`ios`/`android` → `{level: "full"|"partial"|"none", notes?}`；`partial` 必须带非空 `notes`，
  进程外已声明平台不可标 `none`）；`provides.commands` 对象元素可选 `platforms` 数组（命令级平台子集，非空不重复，
  且元素平台的插件级有效等级不得为 `none`）。均为可选字段，旧 manifest 未声明时默认推导为“进程外声明平台 `full`、其余 `none`”，
  运行时行为与 `entry` 启动平台语义不变。
- **反向 RPC（3）**：`zilt/fs`, `zilt/http`, `zilt/settings`,
- **菜单路由**：宿主菜单项内部 id `plugin:<name>:<id>`；点击只解析到 `provides.commands`。
- **registry v2 + lock**：registry v2 校验语义（`checksum` / `min_zilt` / `sandbox` / publish
  离线且版本严格递增）与 `plugins.lock.json` 树哈希校验语义冻结。
  - 兼容性补充（v0.13.0，仅追加不改冻结语义）：`pick` 精确匹配与 v2 字段校验规则不变；范围匹配仅在精确未命中时追加支持；
    lock 新增字段全部可选且非空才输出、树哈希规范不变；`ZILT_PLUGIN_REGISTRY` 与单公钥 `.sig` 格式原样保留。
  - 兼容性补充（v1.x 纯追加）：`plugins.lock.json` 追加可选 `target`、`archive_sha256`（仅预编译 targets 安装时非空写入）；
    `registry v2` 版本条目追加可选 `targets` 数组（`target`/`url`/`sha256`/可选 `tree_sha256`）——版本级 `checksum` 树哈希定义与 v2 必填校验规则不变，
    预编译包完整性由 `target.sha256` 保证、落盘完整性仍由 `lock.tree_sha256`（`treeHashPath`）保证；`verifyTransition` 在既有规则上追加对已有 `targets` 条目的防删除/防篡改校验（允许追加新平台 target）。
- **生成参考**：`docs/PLUGIN_API.md` 是生成物，`zig build check-plugin-api` 门禁保证与源码一致。

## 7. 错误与事件契约

- 现有稳定错误名**只增不改**：1.x 内不重命名、不复用为不同语义；新增错误名按 minor 追加。
- 现有事件名与 payload 字段不破坏；新增字段必须可选（旧前端忽略即兼容）。
- 审计/日志文本不属于契约。

## 8. 变更控制

任何触及本清单的 PR 必须：

1. 同 PR 更新 `src/zilt/governance.zig`（冻结表或弃用矩阵）、本清单与 `docs/DEPRECATIONS.md`；
2. 通过 `zig build test`、`zig build check-docs`、`zig build check-governance`、`zig build check-plugin-api`；
3. 新增/变更公开面在 release notes 标注；弃用项登记矩阵并满足 ≥2 minor 窗口。
