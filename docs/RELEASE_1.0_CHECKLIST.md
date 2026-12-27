# Zilt 1.0 发布清单（1.0.0 已发布，2026-12-27）

> 对应 [`ROADMAP.md`](ROADMAP.md)「1.0 发布准备」。
> **状态：`1.0.0` 已发布（2026-12-27）：tag `v1.0.0`（提交 `1a80642`）触发 CI `52089545400` success 并发布 GitHub Release（Windows x64 `setup.exe` + `zip` 未签名附件）；第三方外审未委托、macOS/Linux 签名公证未执行（见 §4）。**
> 第三方独立认证外审未委托；本次以按运行手册执行的深度审计与整改闭环（[`AUDIT-2026-12-26.md`](security/AUDIT-2026-12-26.md)，
> 11 项发现全部修复带回归）作为 1.0 审计依据，R-7 第三方外审作为可选弹性增强如实披露。

## 1. 阻塞项处置

| 编号 | 阻塞项 | 处置结果 | 证据 / 披露 |
|---|---|---|---|
| R-7 | 安全审计 | **已执行深度审计与整改闭环（非第三方认证）**；独立第三方机构外审未委托，不伪称已外审，按维护者决策作为已披露残余不作为本次发布阻塞（可选后续追加） | [`docs/security/AUDIT-2026-12-26.md`](security/AUDIT-2026-12-26.md)（11 项：1 功能契约/4 Medium/6 Low 全修复）；[`THREAT_MODEL_0.13.md`](security/THREAT_MODEL_0.13.md)；[`EVIDENCE_PACK_0.13.md`](security/EVIDENCE_PACK_0.13.md)；[`AUDIT_RUNBOOK_0.13.md`](security/AUDIT_RUNBOOK_0.13.md) |
| V-1 | 真机验证（macOS / Linux / iOS 硬件项） | **按既定纪律暂缓（边界披露）**：以模拟器 / emulator CI + 编译对齐为 1.0 验证边界，不作为本次发布阻塞；相关能力文档保持已验证边界标注，真机清单保留为后续增强 | `docs/ZILT.md` §8 不排期列表；iOS 模拟器 / Android 模拟器 CI；`scripts/macos/check.sh --build-only` |
| G-1 | 1.0 版本号统一 bump | **已完成**：`build.zig.zon` / `src/project.zig` / `npm/create-zilt-app/package.json` → `1.0.0`；`docs/PLUGIN_API.md` 与文档版本已同步 | 下方 §2 |

## 2. 版本 bump 清单（已完成）

- [x] `build.zig.zon` `.version` = `1.0.0`
- [x] `src/project.zig` `version` = `1.0.0`（运行时经 build options 注入 `zilt.version`）
- [x] `npm/create-zilt-app/package.json` `version` = `1.0.0`
- [x] `zig build gen` / `zig build gen-plugin-api` 重建 `docs/PLUGIN_API.md`（框架版本 **1.0.0**）、`frontend/bindings/**`、`capabilities.json`
- [x] `README.md`（徽章 + 状态段）、`docs/ZILT.md`（基线 + 文档索引）、`docs/GOVERNANCE.md`、`docs/COMPARISON_TAURI2_WAILS3.md` 同步
- [x] `docs/DEPRECATIONS.md` 复核：DEP-001/002/003 最早移除版本 `1.2.0`，1.0 不触发移除；`plugins/official/INDEX.json` 独立版本 1.0.0 无需随框架 bump
- [x] 1.0 验收与发布说明：[`ACCEPTANCE_v1.0.md`](ACCEPTANCE_v1.0.md)、[`RELEASE_NOTES_1.0.0.md`](RELEASE_NOTES_1.0.0.md)

## 3. 发布前门禁（本地全绿；远端 CI 证据见 `ACCEPTANCE_v1.0.md`）

- [x] `zig build` / `zig build -Doptimize=ReleaseFast`、`zig build check-docs` / `check-governance` / `check-plugin-api`
- [x] `zig build test`（657/660 通过 / 2 skip / 仅 1 个既有 AppContainer D: 盘 ACL 环境失败；CI 全平台通过）
- [x] `zig build test-packages`（9 模块测试）与 `node scripts/test-plugin-sdks.mjs`
- [x] `node scripts/gen-official-index.mjs --check`、`node scripts/test-official-plugins.mjs`
- [x] `node scripts/plugin-registry-e2e.mjs`（含审计新增 fail-fast 回归）
- [x] `node scripts/test-agent-mcp.mjs`、`node scripts/test-agent-input.mjs`、`node scripts/test-dev-state.mjs`
- [x] `node scripts/check-security-evidence.mjs`、`node scripts/audit-selfcheck.mjs --full`
- [x] `bash scripts/macos/check.sh --build-only`、`zig build mobile-ios-lib`、`zig build mobile-android-lib`
- [x] iOS 模拟器 / Android 模拟器 CI 绿（0.13.4 代码基线 `fa9e628`：`51598316832` / `51598316796`）
- [x] `docs/ACCEPTANCE_v0.13.md` 0.13.6 与 `docs/ACCEPTANCE_v1.0.md` 按实际结果填写（第三方外审未执行保持未勾，不虚标）

## 4. 发布动作（2026-12-27 已执行）

- [x] 创建 annotated release tag `v1.0.0`（指向提交 `1a80642`）并推送；tag CI run `52089545400` **success**（attempt 1，含 `Package (NSIS + zip)` 与 `Sign & Release`）；同提交 main CI `52089545647`、macOS `52089545712`、Android `52089545426` 均 success（attempt 1）；iOS `52089545376` success（attempt 4，前 3 次纯队列超时重跑）
- [x] GitHub Release 已发布：<https://github.com/WindChenhy/zilt/releases/tag/v1.0.0>（Latest），正文采用 `docs/RELEASE_NOTES_1.0.0.md`（附 `v0.10.8...v1.0.0` compare 链接）；附件为 CI 构建的 `Zilt-1.0.0-x64-setup.exe`（1,373,235 B，sha256 `d455999ee8160a6fcc2b4c3acc2f41b09c5ae695bdca9150611405bdac60d47f`）与 `Zilt-1.0.0-x64.zip`（4,144,522 B，sha256 `4f421513e32622a25925d95f7cb76a7f052733664c9ba2cacbc501c6b32461fa`）
- [ ] 签名 / 公证发行包：**未执行**——`Sign artifacts (signtool, RFC3161)` 因仓库未配置 `WINDOWS_CERTIFICATE_BASE64` / `WINDOWS_CERTIFICATE_PASSWORD` secrets 被跳过（附件未签名）；macOS / Linux 原生安装包与公证不随本次 Release 附件分发，待配置凭据后补发
- [ ] 若后续委托第三方独立安全审计：按 `AUDIT_RUNBOOK_0.13.md` 启动，报告归档 `docs/security/AUDIT-*.md` 并回填
- [ ] **禁止**在未获第三方报告时宣称「已通过外部安全审计」（本次发布材料严格按 R-7 如实披露）

## 5. 已知边界与残余风险（1.0 披露）

- R-7：第三方独立安全审计未委托/未执行；已完成非第三方深度审计与整改（11 项修复），报告如实标注性质。
- V-1：macOS / Linux / iOS 真机验证暂缓；验证边界为模拟器/emulator CI 与编译对齐。
- R-8：OS 沙箱不可用且 `auto` 降级 cooperative；高安全场景应使用 `strict` 并核对 `sandboxMode`。
- AUD-R7-05 残余：registry 与 `.sig` 两文件写入间的极端文件系统故障窗口（种子/参数错误已 fail-fast；registry CI `verify --prev` 兜底）。
- T-07/AUD-R7-02/07 残余：Agent 工具面根内路径校验基于词法归一 + `resolveInside`；根目录由调用方控制。
- 社区运营 / 多语言文档 / 公共插件市场：不排期，不宣称具备。
