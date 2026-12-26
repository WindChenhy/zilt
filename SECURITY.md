# 安全策略（SECURITY）

> 适用范围：Zilt 框架本体（Zig 后端 / 运行时 `ipc.runtime_js` / CLI）、插件宿主与沙箱、
> 更新器与签名工具、WML / 绑定生成器、移动端桥接层。
> 相关文档：[版本治理](docs/GOVERNANCE.md) · [API 冻结清单](docs/API_FREEZE.md) ·
> [安全自查与差距报告](docs/security/AUDIT-2026-12.md) · [威胁模型](docs/ZILT.md#3-安全模型)。

## 支持版本

| 版本线 | 状态 | 安全修复 |
|---|---|---|
| 1.x（1.0.0 起） | 受支持 | 是（最新 minor 线；严重问题回溯到受支持线） |
| 0.11.x–0.13.x | 历史预发布线 | 1.0.0 发布后保留 90 天安全修复窗口 |
| ≤0.10.x | 不受支持 | 否（建议升级到受支持线） |

## 报告漏洞

**请勿通过公开 issue、讨论区或 PR 披露未修复漏洞。**

使用 GitHub 私有安全公告渠道：

<https://github.com/WindChenhy/zilt/security/advisories/new>

报告请尽量包含：

- 受影响版本 / 平台 / 配置（桌面或移动端、是否启用 isolation / CSP / 插件沙箱 / headless / MCP 等）；
- 复现步骤或最小 PoC（可附日志、截图；不要附带真实密钥或他人数据）；
- 影响面（机密性 / 完整性 / 可用性）与建议严重级别；
- 是否已公开或计划公开。

维护者为个人维护者（solo），响应为**尽力而为**：目标是 **3 个工作日内确认收到**，
**7 个工作日内给出初判与下一步**；复杂问题可能需要更长时间，会在私有公告中同步进展。

## 范围

**在范围内**

- IPC 授权与隔离：来源信任 / capability ACL / `deny_commands` / 窗口与方向隔离 / isolation 密封与重放保护；
- 资源边界：`fs` scope 逃逸、`shell` 词法匹配、`http`/`ws` scope、`sql` 参数化、`store` 加密与明文降级；
- 内容安全：CSP/响应头注入、导航逃逸、新窗口策略（`on_new_window` hook 的 fail-closed 语义）、
  自定义协议/资产服务、子 webview 数据分区与隔离注入；
- 更新链：清单验签（ed25519）、差分补丁边界、staging 原子替换、健康确认与回滚、channel/skip；
- 插件系统：manifest 校验、宿主代理 `zilt/fs` / `zilt/http`、设置存储、registry 校验、沙箱
  （Windows AppContainer / Linux bwrap / macOS sandbox-exec 与降级上报）；
- 运行时与 CLI：`runtime_js` 原型冻结/注入、`zilt shot`/`inspector` 等工具面路径处理、
  打包/签名工具（`zilt-sign` / `zilt-keygen` / `zilt-diff`）；
- 移动端：JS/原生桥接、`mobile_plugins` 清单边界、原生插件注册表、深链/权限/存储桥接。

**不在范围内**

- 应用自身业务代码/前端依赖的漏洞（含第三方 npm/WASM/插件自身实现；参见残余风险 R-1）；
- 需要已攻陷本机同用户会话、管理员/root 权限、物理接触或用户自行关闭安全配置（如禁用 CSP、
  明文单实例、`plugin_sandbox=off`）才能触发的问题；
- 已知的决策性残余风险（`docs/ZILT.md` §3.4 R-1..R-8）在文档已如实标注时，欢迎提交改进建议，
  但按残余风险跟踪而非漏洞；
- 仅影响已停止支持版本、且无法在受支持版本复现的问题；
- 拒绝服务仅凭资源耗尽且无边界绕过的单机场景（除非绕过已有配额或导致持久损坏）。

## 处理流程

1. **接收**：维护者在私有 advisory 中确认收到，登记编号（`ZILT-SA-YYYY-NN`，内部跟踪）。
2. **分诊**：复现、定级（Critical / High / Medium / Low）、确认影响版本与是否已有利用。
   初判优先使用 CVSS v3.1 语义，但以可复现影响为准。
3. **修复**：在私有分支修复 + 增加回归测试；必要时同步更新威胁表/残余风险/文档与治理门禁。
4. **协调披露**：与报告者协商披露时间（默认修复发布后 90 天内，或更早经双方同意）；
   受影响的受支持版本发布补丁/次版本；写明升级建议与缓解措施。
5. **公告与 CVE**：在 GitHub Security Advisory 发布公告（适用时通过 GitHub CNA 申请 CVE 编号，
   在公告中记录 CVE / GHSA / 修复版本）；release notes 链接公告。
6. **致谢与复盘**：经报告者同意致谢；严重问题在 `docs/security/` 归档复盘/审计记录。

### 响应目标（尽力而为，非合同 SLA）

| 严重级别 | 初判 | 目标修复/缓解发布 |
|---|---|---|
| Critical（可远程/无交互高危） | 3 个工作日内 | 7 天内或立即缓解 |
| High | 7 个工作日内 | 14 天内 |
| Medium | 14 个工作日内 | 30 天内或下一 minor |
| Low | 20 个工作日内 | 下一 minor / 常规发布 |

### CVE 流程摘要

- 入口：GitHub Security Advisory 私有报告 → 维护者建私有 advisory 草稿；
- 核验：记录受影响版本、攻击路径、修复 diff、回归测试与发布版本；
- CVE 申请：满足条件时经 GitHub CNA（或既有 CVE 分配渠道）申请；未获 CVE 时以 GHSA 编号公告；
- 发布：修复版本 + advisory + release notes + 文档同步；私有 advisory 在发布后公开；
- 归档：公告链接、修复提交、测试与残余风险更新记录于 `docs/security/`（按需建 `advisories/` 归档）。

## 安全港与善意测试

- 仅在**你自己拥有或明确授权**的应用/环境上测试；不要访问、修改或泄露他人数据；
- 不要进行拒绝服务压测、社会工程或物理攻击；
- 给维护者合理时间修复并在披露前保密；遵守本策略的善意研究，维护者不会针对其向平台/法律投诉。

## 安全资源

- 安全自查与差距报告：[`docs/security/AUDIT-2026-12.md`](docs/security/AUDIT-2026-12.md)（0.11.6 内部自查）
- 0.13.x 深度安全审计与整改报告（维护者 + AI 辅助，**非第三方认证**）：[`docs/security/AUDIT-2026-12-26.md`](docs/security/AUDIT-2026-12-26.md)
- 0.13.x 攻击面与威胁表：[`docs/security/THREAT_MODEL_0.13.md`](docs/security/THREAT_MODEL_0.13.md)
- 0.13.x 外审准备证据包：[`docs/security/EVIDENCE_PACK_0.13.md`](docs/security/EVIDENCE_PACK_0.13.md)
- 外部安全审计运行手册（**R-7 独立外部审计未执行**，弹性项待预算/委托）：[`docs/security/AUDIT_RUNBOOK_0.13.md`](docs/security/AUDIT_RUNBOOK_0.13.md)
- 版本治理与 API 冻结：[`docs/GOVERNANCE.md`](docs/GOVERNANCE.md)、[`docs/API_FREEZE.md`](docs/API_FREEZE.md)
- 威胁模型、密码学使用与残余风险：[`docs/ZILT.md`](docs/ZILT.md) §3
