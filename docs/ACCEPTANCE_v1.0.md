# v1.0.0 发布验收清单（2026-12-26 准备 / 2026-12-27 发布）

> 对应 [`ROADMAP.md`](ROADMAP.md)「1.0 发布准备」与 [`RELEASE_1.0_CHECKLIST.md`](RELEASE_1.0_CHECKLIST.md)。
> 纪律：只勾选有**命令输出 / CI 断言 / 单测**证据的项；第三方独立外审未执行保持未勾，不虚标；真机验证按既定边界如实标注。

## 版本与文档同步

- [x] 版本号统一 `1.0.0`：`build.zig.zon`、`src/project.zig`、`npm/create-zilt-app/package.json`；`docs/PLUGIN_API.md` 重建后头部为 `框架版本 **1.0.0**`。
- [x] 文档同步：`README.md`（徽章/状态）、`docs/ZILT.md`（基线/文档索引/R-7）、`docs/GOVERNANCE.md`、`SECURITY.md`（支持版本与审计资源）、`docs/COMPARISON_TAURI2_WAILS3.md`、`docs/ROADMAP.md`、`docs/RELEASE_1.0_CHECKLIST.md`、`docs/RELEASE_NOTES_1.0.0.md`。
- [x] 1.0 冻结面未破坏：`zig build check-governance` 输出能力 77 / runtime 46 / CLI 14 / WML 6 / 插件字段 10 / RPC 3，弃用矩阵 3 项；`zig build check-docs` 与 `zig build check-plugin-api` 通过。
- [x] 弃用窗口复核：DEP-001/002/003 最早移除 `1.2.0`，1.0 不触发移除。

## 安全审计（0.13.6 / R-7 执行）

- [x] 按 `docs/security/AUDIT_RUNBOOK_0.13.md` 执行深度审计并整改：`docs/security/AUDIT-2026-12-26.md` 记录 11 项发现（1 项功能契约、4 Medium、6 Low）全部修复并带回归断言：
  - `agent-input.mjs` WebSocket 帧/消息上限与发现超时；`agent-mcp.mjs` `shot` 位置参数契约修复 + 根内路径校验 + `logs` 尾部有界读 + 跳过符号链接复制；`dev_state.js` 密码字段不落快照；`markdown` 内联递归深度上限；`plugin_registry.zig` v2 插件名校验；`plugin_cli.zig` publish 签名预计算 fail-fast；`cron` 三段范围拒绝；`archive` 非法 mtime 校验；`diff` 纯插入 hunk 起始行修复；`upload` 拒绝 URL 内嵌凭据。
- [x] 回归证据：`zig test src/tools/plugin_registry.zig` 24/24；`plugin-registry-e2e.mjs: ALL PASS`（含无效签名种子 fail-fast 不写文件）；`test-official-plugins.mjs: all passed`（含 6 项审计断言 + markdown 嵌套边界/archive null mtime 回归）；`test-agent-mcp.mjs` / `test-agent-input.mjs` / `test-dev-state.mjs` 全过；`zig build test` 657/660 通过 / 2 skip / 仅既有 AppContainer D: 盘 ACL 环境失败。复审修复提交 `9ed16ab` 远端 CI `52076647226`、macOS `52076647384`、iOS `52076647228`、Android `52076647156` 均 success（attempt 1）。
- [x] 诚实门禁：`node scripts/audit-selfcheck.mjs --full --json` 通过（static 47 项 / full 52 项，0 失败），报告固定字段 `external_audit: "not_executed"`（第三方外审未委托）、`r7_audit_execution: "completed_internal"`、`r7_status: "third_party_not_commissioned"`，全文档无未被否定的「已通过外部审计」类虚假表述。
- [ ] 第三方独立认证外审与报告归档：**未委托/未执行**（R-7 如实保留；按维护者决策以非第三方深度审计 + 披露作为 1.0 审计依据，第三方外审为可选后续增强）。

## 1.0 边界与残余风险披露

- [x] V-1 真机验证：macOS / Linux / iOS 真机项按既定纪律暂缓，验证边界为模拟器 / emulator CI + 编译对齐；相关能力文档逐项标注（不虚勾真机验证）。
- [x] R-8 等残余风险在 `docs/RELEASE_1.0_CHECKLIST.md` §5 与 `AUDIT-2026-12-26.md` §4 如实披露。
- [x] 发布执行（2026-12-27）：annotated tag `v1.0.0`（提交 `1a80642`）推送后 tag CI `52089545400` **success**（含 `Package (NSIS + zip)` / `Sign & Release`），GitHub Release 已发布 <https://github.com/WindChenhy/zilt/releases/tag/v1.0.0>，附件 `Zilt-1.0.0-x64-setup.exe` / `Zilt-1.0.0-x64.zip`（Windows x64，**未签名**：`Sign artifacts (signtool, RFC3161)` 因未配置证书 secrets 跳过）；同提交 main CI `52089545647`、macOS `52089545712`、Android `52089545426` success（attempt 1）、iOS `52089545376` success（attempt 4，前 3 次纯队列超时重跑）；签名/公证安装包与第三方外审未执行保持未勾（见 `RELEASE_1.0_CHECKLIST.md` §4）。

## 全量门禁（本地）

- [x] `zig build`、`zig build check-docs`、`zig build check-governance`、`zig build check-plugin-api`
- [x] `zig build test`（657/660 通过 / 2 skip / 仅既有 AppContainer D: ACL 环境失败）；`zig build test-packages`（9 模块测试）；`zig build -Doptimize=ReleaseFast`
- [x] `node scripts/test-plugin-sdks.mjs`、`node scripts/check-security-evidence.mjs`、`node scripts/gen-official-index.mjs --check`
- [x] `zig build mobile-ios-lib`（3 ABI）、`zig build mobile-android-lib`（2 ABI）、`bash scripts/macos/check.sh --build-only`（`MACOS_CHECK=PASS target=aarch64-macos`）
- [x] `docs/ACCEPTANCE_v0.13.md` 0.13.6 已更新（审计执行闭环 + 第三方外审未勾）

## 远端 CI 取证（推送后回填）

- [x] 提交 `4035f0b`（1.0.0）远端 CI：主 CI `51968487031` **success**（attempt 1，Windows / Linux GTK4 / GTK3 legacy / ARM64 / QEMU 全部步骤含 v0.13.x 与 `Audit readiness self-check` 绿）；Android `51968487059` **success**（attempt 1）；iOS `51968486982` **success**（attempt 2，首次纯队列超时重跑）；macOS `51968487097` **success**（attempt 5，x86_64 首跑成功，arm64 经 4 次纯队列超时重跑后成功）。
