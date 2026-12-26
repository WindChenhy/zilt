# Zilt 0.13.x 外审准备证据包（2026-12-24）

> 对应 [`ROADMAP.md`](../ROADMAP.md) 0.13.5；配套 [`THREAT_MODEL_0.13.md`](THREAT_MODEL_0.13.md)。
> **诚实声明**：本包为维护者整理的内部预审证据，**不含第三方独立审计报告**；R-7 仍为开放弹性项。

## 1. 审计范围与基线

- 代码基线：`0.13.1`–`0.13.4` 全部落地提交（`f3b41c7`、`05f1579`、`fa9e628`）+ 0.13.5 预审整改；1.0 冻结面保持不变。
- 重点范围：多源 registry / 验签链与防回滚、10 个官方插件与统一索引、`zilt mcp agent` 生命周期与虚拟输入、热重载状态、菜单/托盘模板图标、移动 SQL/WS/dialog/原生上下文与 SQL 驱动包。
- 不在范围：社区运营、真机验证项（V-1）、第三方应用业务逻辑。

## 2. 构建产物签名校验清单（外审核对项）

| 产物 | 生成步骤 | 校验方式 | 当前证据 |
|---|---|---|---|
| `zig-out/bin/zilt` / `zilt-app`（三桌面平台 + ARM64） | `zig build` / `zig build -Doptimize=ReleaseFast` | CI 全矩阵构建 + 单测 + 冒烟；发布包签名流程见 `SECURITY.md` / CI `RPM / AUR / package signing (L5)` 与 Windows `signtool` 步骤 | 主 CI 全绿（0.13.0 `51351149813`；后续 run 见 `ACCEPTANCE_v0.13.md`） |
| 独立 Zig 包（9 模块） | `zig build test-packages` | 各包独立测试产物 + `examples/standalone-packages` | `Standalone packages & plugin SDK E2E (v0.12.4)` CI 绿 |
| 官方插件索引 `plugins/official/INDEX.json` | `node scripts/gen-official-index.mjs` | `node scripts/gen-official-index.mjs --check` 确定性校验（LF 归一） | Windows + Linux GTK4 CI `Official plugin catalog & index check (v0.13.1)` |
| 插件 registry 签名 | `zilt plugin publish --sign-key` / `plugin registry sign` | 32 字节种子 ed25519、裸签名/多签信封、`plugin registry verify --pubkey --require-signature --prev` | `scripts/plugin-registry-e2e.mjs` 全 PASS；Node `crypto.verify` 交叉验证 |
| 官方插件源码守卫 | `scripts/test-official-plugins.mjs` | 禁 `fetch(` / `node:fs|http|https|net|child_process` / `require(...)` / `execSync|spawn(` | `official plugins: all passed`（10 插件） |
| 生成文档 `docs/PLUGIN_API.md` | `zig build gen-plugin-api` | `zig build check-plugin-api` 逐字节比对 | CI 全绿 |

> 注：当前仓库为源码开发阶段，**未生成带发行签名的最终安装包**；发布签名/公证按 `SECURITY.md` 与 CI 打包步骤执行，不伪称已签名发布。

## 3. 权限矩阵

### 3.1 能力矩阵（1.0 冻结，不可扩张）

- `interface.zig` 能力 77 项；runtime 顶层 46（`frozen_runtime_api`）、CLI 14（`frozen_cli_commands`）、WML 6、插件 manifest 字段 10、插件反向 RPC 3（`zilt/fs` / `zilt/http` / `zilt/settings`）。
- 校验门禁：`zig build check-docs`、`zig build check-governance`、`zig build check-plugin-api`；`commands.metadata` 在 Agent MCP E2E 中同源断言 46/14。

### 3.2 官方插件最小权限（10 个）

| 插件 | `permissions.fs` | `permissions.http` | 命令数 | 宿主代理 / 说明 |
|---|---|---|---|---|
| `archive` | `appData/**` | 无 | 2 | `zilt/fs`，store-only ZIP + CRC32 |
| `backup` | `appData/**` | 无 | 2 | `zilt/fs`，JSON 归档 |
| `cron` | 无 | 无 | 2 | 纯计算 UTC cron |
| `crypto` | 无 | 无 | 4 | Node 标准 `crypto`，SHA-256/HMAC/编解码 |
| `diff` | 无 | 无 | 2 | 纯计算 LCS / JSON diff |
| `github` | 无 | `https://api.github.com/**` | 3 | `zilt/http` |
| `llm` | 无 | `https://api.openai.com/**` | 1 | `zilt/http`，密钥仅 env |
| `markdown` | 无 | 无 | 3 | 纯计算 HTML 转义 + 链接白名单 |
| `rss` | 无 | `https://**` | 1 | `zilt/http` |
| `upload` | `appData/**` | `https://**` | 3 | `zilt/fs` + `zilt/http` 分块上传 |

逐字节权威清单见 [`plugins/official/INDEX.json`](../../plugins/official/INDEX.json)，由 `scripts/gen-official-index.mjs` 生成并 `--check` 校验。

### 3.3 Agent MCP 权限与默认开关

| 维度 | 默认 | 显式授权 |
|---|---|---|
| `ZILT_AGENT_ROOT` | cwd | 建议显式设置工程根；所有写入 `resolveInside` 二次确认 |
| `ZILT_AGENT_TOOLS` | 4 个只读（`project.templates`/`project.doctor`/`commands.metadata`/`logs`） | 逗号列表或 `*`；`*` 不含 `input.*` |
| `ZILT_AGENT_VIRTUAL_INPUT` | 关闭（`0`/未设） | `1` + `ZILT_AGENT_TOOLS` 显式包含 `input.*`；仅 Windows 实装 |
| `ZILT_AGENT_AUDIT` | `1`（`<root>/.zilt-agent/audit.jsonl`） | `0` 关闭（仅调试） |

## 4. 依赖 / SBOM 清单

- **Zig 包依赖**（`build.zig.zon` + `packages/*/build.zig.zon`）：`http-shared`、`ws-std`、`sqlite-ffi`、`plugin-kit`、`mysql-driver`、`postgres-driver`、`app-meta-opts`、`flavor-gen`、`zilt-assets`；框架本体无第三方 Zig 运行时依赖，MySQL/PG 为纯 Zig 协议实现。
- **Node 运行时**：官方插件与 Agent MCP 仅用 Node 内建模块（`node:readline`、`node:crypto`、`node:fs`、`node:path`、`node:url`、`node:net`、`node:child_process`、`node:http`、`node:vm` 等；其中官方插件禁用 `node:fs/http/https/net/child_process`，仅 Agent 开发工具面在根边界内受控使用）。
- **前端 / SDK**：`npm/create-zilt-app/package.json` 与 `packages/plugin-sdk-ts/package.json`、`packages/plugin-sdk-zig`；`frontend/bindings/zilt.ts` 由 `zig build gen` 生成；`zilt-plugin-test` 与 TS SDK 测试见 `scripts/test-plugin-sdks.mjs`。
- **无外部 registry 依赖**：官方插件精选集与多源 registry 为本地/自托管技术基座，不依赖 npm/crates.io 公共市场运营。
- 可由 `node scripts/check-security-evidence.mjs --json` 复核依赖清单、权限矩阵与文档完整性。

## 5. 预审门禁与 CI 证据

| 门禁 | 命令 | CI 覆盖 |
|---|---|---|
| 冻结与文档漂移 | `zig build check-docs` / `check-governance` / `check-plugin-api` | Windows / Linux GTK4 / GTK3 / macOS |
| 单测 | `zig build test`、`zig build test-packages` | 全平台（本机基线仅 1 个既有 AppContainer D: ACL 失败，CI 通过） |
| 官方插件 | `node scripts/gen-official-index.mjs --check`、`node scripts/test-official-plugins.mjs` | Windows / Linux GTK4 |
| 多源 registry | `node scripts/plugin-registry-e2e.mjs` | Windows / Linux GTK4 |
| Agent MCP / 虚拟输入 | `node scripts/test-agent-mcp.mjs`、`node scripts/test-agent-input.mjs` | Windows / Linux GTK4 |
| 热重载状态 | `node scripts/test-dev-state.mjs` | Windows / Linux GTK4 |
| 预审证据 | `node scripts/check-security-evidence.mjs` | Windows / Linux GTK4 |
| 深度审计与整改 | `docs/security/AUDIT-2026-12-26.md` + `node scripts/audit-selfcheck.mjs --full` | 本地全过（静态 22 / 全量 27）；CI 静态门禁 |

远端 CI 证据：最终 HEAD `260588c` 的主 CI `51606239089` 与 macOS `51606239185` 均 **success**（attempt 1，Windows / Linux GTK4 的 0.13.0–0.13.5 全部步骤 + `Unit tests` + `check-plugin-api` 绿）；`e0038b1` 的主 CI `51598925897` **success**，macOS `51598925871` 经 3 次纯队列超时重试后 attempt 4 **success**；0.13.4 代码 HEAD `fa9e628` 的 iOS `51598316832`、Android `51598316796`、macOS `51598316792` 与主 CI `51598316798` 均 **success**；0.13.2/0.13.3 HEAD `05f1579` 的 CI `51595623371` 与 macOS `51595623484`（attempt 3，队列重试后）均 **success**；0.13.0 HEAD `0bd2091` 的 CI `51351149813` / iOS `51351150073` / macOS `51351149868` 全 success。详见 `docs/ACCEPTANCE_v0.13.md`。

1.0.0 发布准备提交 `4035f0b`（含深度审计整改与版本 bump）：主 CI `51968487031`、Android `51968487059`、iOS `51968486982`、macOS `51968487097` 均 **success**（macOS 经 4 次 arm64 纯队列超时重跑后 attempt 5 成功；iOS attempt 2；详见 `docs/ACCEPTANCE_v1.0.md`）。

## 6. 对外开放状态

- R-7 独立外部安全审计：**第三方机构未委托 / 未执行**；2026-12-26 已按运行手册完成非第三方深度审计与整改闭环（`docs/security/AUDIT-2026-12-26.md`，11 项发现全部修复带回归），第三方外审保留为可选弹性增强并如实披露。
- V-1 真机验证：**开放**，macOS / Linux / iOS 真机验证按既定纪律暂缓，仅模拟器 / emulator CI 与编译对齐。
