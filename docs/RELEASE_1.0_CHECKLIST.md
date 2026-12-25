# Zilt 1.0 发布就绪清单（草案，暂缓执行）

> 对应 [`ROADMAP.md`](ROADMAP.md)「1.0 发布准备（暂缓：等 0.13.6 收尾后统一 bump + 发布校验）」。
> **状态：未启动 / 多项阻塞开放。** `build.zig.zon` 与 `npm/create-zilt-app/package.json` 当前仍为 `0.10.9`；
> 在 R-7 第三方独立安全审计收尾前**不得**宣布 1.0 或 bump 版本号。

## 1. 阻塞项（必须清零后才能发布 1.0）

| 编号 | 阻塞项 | 当前状态 | 关闭条件 |
|---|---|---|---|
| R-7 | 独立外部安全审计 | **开放 / 未执行**（预算/委托未批；0.13.5 威胁表与证据包已就绪，见 `docs/security/AUDIT_RUNBOOK_0.13.md`） | 第三方报告归档 `docs/security/AUDIT-*.md`；Critical/High 修复 + 回归；发布说明如实披露 |
| V-1 | 真机验证（macOS / Linux / iOS 硬件项） | **暂缓**（仅模拟器/emulator CI 与编译对齐，见 `docs/ZILT.md` §8 不排期列表） | 建立真机验证清单并执行（更新器差分/`auto_restart`、桌面文件关联、WebView profile、跨平台二进制 IPC、iOS Keychain、推送真机等） |
| G-1 | 1.0 版本号统一 bump | **未执行**（仍为 `0.10.9`） | 见 §2 版本 bump 清单全部同步并重新生成生成物 |

## 2. 版本 bump 清单（G-1，R-7 收尾后执行）

- [ ] `build.zig.zon` `.version` → `1.0.0`
- [ ] `npm/create-zilt-app/package.json` `version` → `1.0.0`（及依赖它的文档示例）
- [ ] `zig build gen` / `zig build gen-plugin-api` 重建 `docs/PLUGIN_API.md`（头部版本随 `zilt.version`）、`frontend/bindings/**`、`capabilities.json`
- [ ] `README.md` 状态段与 `docs/ZILT.md` 版本描述同步；`docs/API_FREEZE.md` 冻结目标 1.0.0 保持
- [ ] `docs/DEPRECATIONS.md` 复核：DEP-001/002/003 最早移除版本 `1.2.0`，1.0 不触发移除，仅确认文档与实现一致
- [ ] `plugins/official/INDEX.json` / README 无需随框架 bump（官方插件独立 1.0.0）
- [ ] 全量门禁重跑（见 §3）并全绿

## 3. 发布前门禁（全绿才可打 tag）

- [ ] `zig build` / `zig build -Doptimize=ReleaseFast`（Windows / Linux GTK4 / Linux GTK3 legacy / macOS 双架构 / ARM64 cross+native / QEMU）
- [ ] `zig build test`（CI 全平台零失败；本机已知仅 D: 盘 ACL 限制下 1 个 AppContainer 失败）
- [ ] `zig build test-packages`（9 模块测试）与 `node scripts/test-plugin-sdks.mjs`
- [ ] `zig build check-docs` / `check-governance` / `check-plugin-api`
- [ ] `node scripts/gen-official-index.mjs --check`、`node scripts/test-official-plugins.mjs`
- [ ] `node scripts/plugin-registry-e2e.mjs`
- [ ] `node scripts/test-agent-mcp.mjs`、`node scripts/test-agent-input.mjs`、`node scripts/test-dev-state.mjs`
- [ ] `node scripts/check-security-evidence.mjs`、`node scripts/audit-selfcheck.mjs --full`
- [ ] `bash scripts/macos/check.sh --build-only`、`zig build mobile-ios-lib`、`zig build mobile-android-lib`
- [ ] iOS 模拟器 / Android 模拟器 CI 绿（`mobile.yml` / `android.yml`）
- [ ] `docs/ACCEPTANCE_v0.13.md` 中 0.13.6 与 R-7 项按实际结果回填（外审未完成前保持未勾）

## 4. 发布产物与公告

- [ ] 安装包签名/公证按 `SECURITY.md` 与 CI `RPM / AUR / package signing`、Windows `Signtool` 步骤执行；产物校验和与签名清单归档
- [ ] `SECURITY.md` 支持版本表更新为 1.0.x
- [ ] Release notes：披露 1.0 范围、兼容性/冻结面、弃用窗口、已知残余风险（R-7 审计结论、V-1 真机边界、R-8 auto 降级 cooperative 等）
- [ ] **禁止**在未获第三方报告时宣称「已通过外部安全审计」

## 5. 当前已完成的前置基础

- 1.0 治理与 API 冻结：0.11.6（`docs/API_FREEZE.md`、`docs/GOVERNANCE.md`、`docs/DEPRECATIONS.md`、`SECURITY.md`）
- 0.11.x–0.13.5 全部可验证切片已落地并在 CI 收口（见 `docs/ROADMAP.md` 与 `docs/ACCEPTANCE_v0.13.md`）
- 0.13.5 外审准备证据包：`docs/security/THREAT_MODEL_0.13.md`、`docs/security/EVIDENCE_PACK_0.13.md`
- 0.13.6 审计运行手册与自检运行器：`docs/security/AUDIT_RUNBOOK_0.13.md`、`scripts/audit-selfcheck.mjs`
