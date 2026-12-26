# Zilt 1.0.0 发布说明（草稿，待打 tag / 发布）

> 状态：`1.0.0` 版本 bump 与发布门禁验证完成（2026-12-26）；**尚未创建 release tag / 签名安装包**。
> 本文件为发布说明草稿，发布动作见 [`RELEASE_1.0_CHECKLIST.md`](RELEASE_1.0_CHECKLIST.md) §4。

## 亮点

- **桌面三平台 + iOS / Android 移动端**：系统 WebView 桌面框架（Windows / Linux GTK4+GTK3 legacy / macOS）与移动端同等能力清单（77 项能力枚举；平台清单 63 / 54 / 41 / 28 / 28）。
- **1.0 API 冻结与治理**：能力 77 / `window.zilt` 顶层 46 / CLI 14 / WML 6 / 插件 manifest 字段 10 / 反向 RPC 3；弃用策略（≥2 minor 窗口，3 项矩阵）与 `zig build check-governance` 门禁。
- **插件生态**：多源 registry（`ZILT_PLUGIN_REGISTRIES` 优先级/去重/拉取失败回退，验签失败硬拒绝）、semver 范围 + `min_zilt`、ed25519 keyring 轮换与多签信封、`plugin publish` 签名/sequence/防回滚、lock 来源摘要；10 个官方 MCP 插件精选集与确定性索引。
- **Agent 驱动**：`zilt mcp agent`（冻结 `mcp` 下的 10 个生命周期工具 + 10 个默认关闭的虚拟输入工具），统一 `{ok,tool,data,error}`、工程根边界、工具级 ACL、JSONL 审计，Windows CDP 虚拟输入闭环。
- **体验与可复用库**：`zig build dev` 热重载状态保留（tab/滚动/焦点/草稿）；菜单/托盘 8 个 `zilt:<name>` 原生/模板图标；6 个独立 Zig 包（`http_shared`/`ws_std`/`sqlite_ffi`/`plugin-kit`/`mysql_driver`/`postgres_driver`）、TS/Zig 插件 SDK、MySQL/PostgreSQL 纯协议驱动。

## 安全

- 0.11.6 内部自查（`docs/security/AUDIT-2026-12.md`）关闭 3 项缺陷；0.13.5 威胁表（`THREAT_MODEL_0.13.md`）与证据包（`EVIDENCE_PACK_0.13.md`）。
- 0.13.6 按 `AUDIT_RUNBOOK_0.13.md` 执行深度审计（`AUDIT-2026-12-26.md`）：**11 项发现全部修复并带回归**（1 项功能契约、4 Medium、6 Low），无开放 Critical/High。
- **审计性质如实披露**：本次审计由维护者 + AI 辅助执行，**不是独立第三方认证外审**；独立第三方外审尚未委托/执行（R-7 可选弹性增强）。本发布不得声称已通过外部审计。

## 已知边界

- 真机验证缺口（V-1）：macOS / Linux / iOS 真机行为验证按项目纪律暂缓；以模拟器 / emulator CI 与编译对齐为验证边界。
- 插件沙箱 `auto` 在 OS 沙箱不可用时降级 `cooperative`（`sandboxMode` 如实上报，高安全场景建议 `strict`）。
- 社区运营、多语言文档、公共插件市场不排期。
- 发布前需完成 `RELEASE_1.0_CHECKLIST.md` §4：tag、签名/公证发行包、校验和归档与 GitHub Release 发布。

## 升级提示

- 0.x 预发布用户：API 冻结面保持兼容；弃用项 DEP-001/DEP-002/DEP-003 最早 1.2.0 移除，详见 `docs/DEPRECATIONS.md`。
- 配置：`build.zig.zon` / `npm/create-zilt-app` 版本同步为 `1.0.0`；旧工程可用 `zilt upgrade` 补齐独立包接线。
