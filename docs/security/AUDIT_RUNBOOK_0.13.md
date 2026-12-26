# Zilt 0.13.x 外部安全审计运行手册（R-7 收尾准备）

> 对应 [`ROADMAP.md`](../ROADMAP.md) 0.13.6；承接 [`THREAT_MODEL_0.13.md`](THREAT_MODEL_0.13.md) 与
> [`EVIDENCE_PACK_0.13.md`](EVIDENCE_PACK_0.13.md)。
>
> **执行记录（2026-12-26）**：已按本手册 §3 完成一次深度审计并整改（11 项发现全部修复，见 [`AUDIT-2026-12-26.md`](AUDIT-2026-12-26.md)，非第三方认证）。
> **独立第三方机构外审仍未委托/未执行**；本手册保留供后续第三方委托复核使用。任何发布材料不得宣称已通过外部审计。

## 1. 启动条件（Kickoff）

1. 预算/外部机构协调已批准（R-7 从「开放」转「已委托」）。
2. 冻结审计基线提交（以 `main` 上最新 `docs/security/EVIDENCE_PACK_0.13.md` 记录的 HEAD 为准；如审计期间有新提交，记录增量范围）。
3. 确认审计范围、接触窗口（联系人/私有报告渠道见 [`SECURITY.md`](../../SECURITY.md)）、保密与披露安排。
4. 运行 `node scripts/audit-selfcheck.mjs --json --full` 并附带输出，确认进入审计前自检全过。

## 2. 审计范围

| 边界 | 范围 | 入口/材料 |
|---|---|---|
| B1 移动端桥接 | SQL / WS / dialog / 原生插件上下文（模拟器证据）、ACL/权限默认拒绝 | `docs/ZILT.md` §2.7/§6、`src/zilt/platform/ios\|android/**`、`mobile_dialog.zig` |
| B2 资源与驱动 | fs scope/路径逃逸、shell、http/ws、MySQL/PostgreSQL 纯协议驱动 | `packages/mysql-driver`、`packages/postgres-driver`、`src/zilt/sql_drivers.zig` |
| B3 插件供应链 | 多源 registry 优先级/去重回退、验签 keyring 轮换、semver + `min_zilt`、publish 签名/sequence/防回滚、lock 来源摘要 | `src/tools/plugin_registry.zig`、`plugin_semver.zig`、`plugin_lock.zig`、`plugin_cli.zig` |
| B4 官方插件 | 10 个官方插件最小权限、源码守卫、确定性索引/README、fixtures | `plugins/official/**`、`scripts/gen-official-index.mjs`、`scripts/test-official-plugins.mjs` |
| B5 Agent 生命周期 | `zilt mcp agent` 10 工具、根边界、工具级 ACL、JSONL 审计 | `scripts/agent-mcp.mjs`、`agent-mcp-core.mjs` |
| B6 虚拟输入 | `input.*` 10 工具、CDP WebSocket 客户端、默认关闭双开关、平台门控、闭环截图/断言 | `scripts/agent-input.mjs`、`scripts/test-agent-input.mjs` |
| B7 开发态热重载 | `dev_state.js` 惰性状态快照、上限/键净化、不触碰冻结面 | `frontend/dev_state.js`、`src/tools/dev_state.zig`、`src/tools/dev.zig` |
| B8 菜单/托盘 | `zilt:<name>` 模板图标白名单、原生加载、`menu.set`/`show_menu` | `src/zilt/menu_icons.zig`、`src/zilt/menu_model.zig`、`platform/windows/menu.zig` |
| 既有面复核 | IPC/ACL/isolation、更新链、沙箱与降级上报 | `docs/security/AUDIT-2026-12.md`、`docs/API_FREEZE.md` |

不在范围：第三方前端依赖/插件业务逻辑、社区运营、需真机硬件验证项（V-1，另行记录）。

## 3. 可复现自检命令

```sh
# 静态门禁（秒级；CI 已接入）
node scripts/audit-selfcheck.mjs --json
node scripts/check-security-evidence.mjs --json
node scripts/gen-official-index.mjs --check

# 全量端到端 + 单测（本地/CI）
node scripts/audit-selfcheck.mjs --json --full
node scripts/test-official-plugins.mjs
node scripts/plugin-registry-e2e.mjs
node scripts/test-agent-mcp.mjs
node scripts/test-agent-input.mjs
node scripts/test-dev-state.mjs

# 构建与治理
zig build
zig build check-docs
zig build check-governance
zig build check-plugin-api
zig build test
bash scripts/macos/check.sh --build-only
zig build mobile-ios-lib && zig build mobile-android-lib
```

`audit-selfcheck.mjs` 的 JSON 报告固定字段：`external_audit: "not_executed"`、`r7_status: "open"`、
`open_blockers_1_0: [R-7, V-1, G-1]`，并包含静态/全量检查明细；任何失败退出码非 0。

## 4. 证据索引

| 证据 | 位置 |
|---|---|
| 威胁表与残余风险 | [`THREAT_MODEL_0.13.md`](THREAT_MODEL_0.13.md)（T-01–T-14、PRE-0135-01..03） |
| 证据包（范围/签名清单/权限矩阵/SBOM） | [`EVIDENCE_PACK_0.13.md`](EVIDENCE_PACK_0.13.md) |
| 0.11.6 内部自查报告 | [`AUDIT-2026-12.md`](AUDIT-2026-12.md)（外审未执行） |
| 治理/冻结/弃用 | [`GOVERNANCE.md`](../GOVERNANCE.md)、[`API_FREEZE.md`](../API_FREEZE.md)、[`DEPRECATIONS.md`](../DEPRECATIONS.md) |
| 验收与 CI run | [`ACCEPTANCE_v0.13.md`](../ACCEPTANCE_v0.13.md)、`ROADMAP.md` |
| 漏洞报告与 CVE 流程 | [`SECURITY.md`](../../SECURITY.md) |

## 5. 发现受理与关闭

- 外部审计发现按 [`SECURITY.md`](../../SECURITY.md) 分级时限处理；内部跟踪编号延续 `AUD-YYYY-NN` 或审计机构编号。
- 高危/严重问题：修复 + 回归测试 + 公告（CVE/GHSA 如适用）+ 证据更新，作为 1.0 发布门禁；未关闭前不得发布 1.0。
- 修复后重新运行 `node scripts/audit-selfcheck.mjs --json --full` 与 CI 全矩阵，结论写入审计报告与验收清单。

## 6. 审计报告归档规范

第三方报告归档为 `docs/security/AUDIT-<YYYY>-<NN>.md`（或附 PDF/链接），必须包含：

- 审计机构、日期、基线提交、范围与方法；
- 发现列表（严重度、影响、复现/证据、修复提交与回归、残余状态）；
- 明确声明报告为第三方出具，以及未覆盖范围；
- 与 `THREAT_MODEL_0.13.md` / `EVIDENCE_PACK_0.13.md` 的映射。

在真实第三方报告归档前，`ROADMAP.md`、`ACCEPTANCE_v0.13.md` 与 `RELEASE_1.0_CHECKLIST.md` 的 R-7 项必须保持未完成/开放；禁止用内部自查替代并宣称外审通过。

## 7. 退出标准（0.13.6 关闭条件）

1. 第三方审计报告已归档且范围覆盖 §2；
2. 所有 Critical/High 发现已修复并带回归测试（或经风险接受登记且经审计方确认）；
3. 全平台 CI（Windows / Linux GTK4 / GTK3 legacy / macOS / iOS 模拟器 / Android 模拟器）绿；
4. 残余风险表更新，发布说明准确披露审计范围与结论。
