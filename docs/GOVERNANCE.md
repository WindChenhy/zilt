# Zilt 版本治理（v0.11.6 / 1.0 冻结）

> 适用范围：Zilt 框架本体、运行时、CLI、插件 v2 契约、WML 与生成绑定。
> 相关文档：[API_FREEZE.md](API_FREEZE.md) · [DEPRECATIONS.md](DEPRECATIONS.md) ·
> [SECURITY.md](../SECURITY.md) · [安全自查报告](security/AUDIT-2026-12.md) · [ROADMAP.md](ROADMAP.md)。

## 1. 版本策略

| 时期 | 语义 |
|---|---|
| 0.x（≤0.11.x） | 预发布线：minor 可能包含破坏性变更，但每次破坏性变更必须在发布说明写明迁移方式；0.11.x 内不再新增能力枚举 |
| 1.0.0 起 | 严格 SemVer：`MAJOR.MINOR.PATCH`。**MAJOR** = 删除/改名/破坏性语义变更；**MINOR** = 向后兼容的能力/API 追加与弃用宣告；**PATCH** = 缺陷/安全修复，不改变公开契约 |
| 1.x 冻结 | [API_FREEZE.md](API_FREEZE.md) 列出的能力枚举、`window.zilt` 顶层面、CLI 顶层命令、WML 属性、插件 v2 契约与错误/事件名冻结：不删除、不改名、不破坏既有语义；新增按 minor 追加并同 PR 登记 |

版本号唯一来源 `src/zilt/version.zig`；文档数字由 `zig build check-docs` 校验，治理清单由
`zig build check-governance` 校验。`build.zig.zon` 版本与发布 tag 在发版流程同步（当前仓库为 `1.0.0`；2026-12-26 完成发布前门禁验证，2026-12-27 发布 tag `v1.0.0` 与 GitHub Release；Windows 附件未签名、macOS/Linux 公证包未随附件分发）。

## 2. API 冻结流程

1. **登记**：新增/变更公开面 → 同 PR 更新 `src/zilt/governance.zig`（`frozen_*` 表）、
   [API_FREEZE.md](API_FREEZE.md)（及能力项时的 `platform/interface.zig` 与 §2 能力矩阵）。
2. **校验**：CI 运行 `zig build check-governance`（真实 runtime 顶层键 / CLI 命令 / 能力枚举与文档比对）
   + `zig build check-docs`（能力数字）+ `zig build check-plugin-api`（插件生成物漂移）。
3. **评审**：破坏性变更只能进 major；minor 只接受追加式变更与弃用宣告；PR 说明需写明变更分类。
4. **发布**：release notes 标出新增面与弃用宣告；任何冻结面变更必须可从 release notes 追溯到本清单。

## 3. 弃用策略（≥2 个 minor 窗口）

- 宣告版本 `since`，最早移除版本 `removal_not_before`：
  - 同 major：`removal.minor >= since.minor + 2`（1.0 宣告 → 最早 1.2 移除）；
  - 跨 major：最早为下一 major 的第二个 minor（`X.2.0`；0.11.6 宣告 → 最早 1.2.0）；
  - `removal` 必须严格晚于 `since`；预发布/构建后缀不参与比较。
- 弃用期内保持可用与既有语义，提供替代路径与迁移提示；**禁止无替代弃用**；移除前再次在发布说明声明。
- 数据源：`src/zilt/governance.zig` `deprecations`；矩阵：[DEPRECATIONS.md](DEPRECATIONS.md)。
- 自动校验：`zig build check-governance` 检查窗口、字段、唯一性与文档逐项一致；单测覆盖过短窗口拒绝。
- 安全例外：活跃利用漏洞可提前收紧/禁用（见 SECURITY.md），需在安全公告列明迁移路径；常规移除仍守窗口。

## 4. 安全治理

- **漏洞报告与 CVE 流程**：见根目录 [SECURITY.md](../SECURITY.md)（私有报告渠道、响应时限、公告与 CVE 申请、
  支持版本、安全港）。
- **安全自查与审计档案**：见 [docs/security/AUDIT-2026-12.md](security/AUDIT-2026-12.md)（0.11.6 内部自查）。
  0.13.x 新增 [THREAT_MODEL_0.13.md](security/THREAT_MODEL_0.13.md)、[EVIDENCE_PACK_0.13.md](security/EVIDENCE_PACK_0.13.md)、
  [AUDIT_RUNBOOK_0.13.md](security/AUDIT_RUNBOOK_0.13.md) 与深度审计执行报告 [AUDIT-2026-12-26.md](security/AUDIT-2026-12-26.md)
  （按运行手册执行，11 项发现全部修复带回归；**非第三方认证**）。
  **独立第三方外部安全审计尚未委托/执行**（R-7 弹性项，待预算/协调），报告内已明确标注，不冒充外审结论；门禁
  `node scripts/check-security-evidence.mjs` 与 `node scripts/audit-selfcheck.mjs` 防止虚假外审声明。
- **威胁模型与残余风险**：`docs/ZILT.md` §3.2/§3.4/§3.5 是安全设计与自查基线；每次新增能力必须同步
  威胁表与残余风险；R-1..R-8 在审计报告中逐项跟踪。
- **安全发布**：修复随最近受支持线 patch/minor 发布；修复 PR 带回归测试；公告记录 CVE/GHSA（如适用）与致谢。

## 5. 门禁清单

| 门禁 | 校验内容 |
|---|---|
| `zig build test` | 框架 + 工具链单测（含 `governance.zig` 窗口规则 / 校验器单测） |
| `zig build check-docs` | README / ZILT 能力数字与 `interface.zig` 一致 |
| `zig build check-governance` | 冻结清单（能力/runtime/CLI/WML/plugin v2）与源码一致；弃用矩阵窗口与文档一致；治理/安全文档存在 |
| `zig build check-plugin-api` | `docs/PLUGIN_API.md` 生成物漂移 |
| `zig build check-plugin-ts` / CI 模板检查 | 插件 TS 绑定 / 模板一致性 |
