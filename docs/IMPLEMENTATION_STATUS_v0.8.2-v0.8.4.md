# Zilt v0.8.2–v0.8.4 实施进度与变更说明

> 状态日期：2026-12-03
> 起点版本：v0.8.1（基线提交 `357f870da483b2c01299c66b869034ccd5e8e52d`）
> 目标版本：v0.8.4（当前源码版本）
> 发布边界：未创建 commit、未 push、未打 tag、未发 Release

## 1. 结论摘要

任务台账 Task 1–12 已全部实现，源码版本升到 **0.8.4**。Windows 主机上的完整
本地验证矩阵全部通过；Linux GTK3/GTK4 与 macOS 的原生运行验证由 CI 承担
（Windows 主机无法本地执行）。

一句话：**v0.8.2–v0.8.4 的功能、文档、生成器与 CI 接线已完成，等待本地提交与
三平台 CI 复核。**

## 2. 任务进度

| 任务 | 目标版本 | 内容 | 状态 |
|---|---|---|---|
| Task 1 | v0.8.2 | manifest `contributes.menus/settings`、严格校验、sandbox 字段保留与 bwrap/sandbox-exec 包装接入 | 完成 |
| Task 2 | v0.8.2 | `plugin_settings.zig`：schema 子集、默认值合并、原子持久化与大小限制 | 完成 |
| Task 3 | v0.8.2 | Host 设置 RPC、反向 `zilt/settings`、前后端 `settings/setSetting`、四套 dispatcher | 完成 |
| Task 4 | v0.8.2 | Host 菜单注册表、`menuEntries` / `resolveMenuCommand`、菜单变化回调 | 完成 |
| Task 5 | v0.8.2 | Windows 原生 app/tray 菜单、菜单重建、点击跨线程派发 | 完成 |
| Task 6 | v0.8.2 | Linux GTK3/GTK4 原生 app/tray 菜单、点击 worker、资源生命周期 | 完成（Windows 交叉验证；Linux 原生由 CI） |
| Task 7 | v0.8.2 | macOS 动态 app menu、`NSStatusItem` 托盘菜单、字符串 id 路由 | 完成（macOS 交叉编译通过；原生由 CI） |
| Task 8 | v0.8.2 | demo/template v2、`--with-settings` / `--with-menu`、设置持久化 E2E、三平台菜单探针 | 完成 |
| Task 9 | v0.8.3 | registry v1/v2 兼容、v2 校验、确定性渲染、离线 `plugin publish` | 完成 |
| Task 10 | v0.8.3 | 递归插件发现、`github` / `llm` / `rss` / `backup` 官方插件 + mock host 测试 | 完成 |
| Task 11 | v0.8.4 | `PLUGIN_API.md` 生成器/漂移检查、README/PLUGINS/ROADMAP/THREAT_MODEL/SECURITY_CHECKLIST 同步 | 完成 |
| Task 12 | v0.8.4 | 三平台 CI 接入、`scripts/plugin-v2-e2e.mjs`、版本 0.8.4、完整验证 | 完成（CI 实际运行待提交后触发） |

进度统计：**12/12 已实现。**

## 3. 主要变更

### 3.1 插件贡献面（v0.8.2）

- manifest v2：`contributes.menus`（app/tray）与 `contributes.settings`，含严格字段/
  长度/command 引用校验；未知字段拒绝。
- 设置存储：`<appData>/plugins/<name>/settings.json`，schema 子集
  （object/string/integer/number/boolean/array/enum/nullable/default/required），
  默认值读取合并不落盘，写入临时文件 + 原子替换；上限 64 KiB / 16 KiB / 128 键 /
  256 数组项 / 深度 8。
- Host API：`plugins.settings(name)` / `plugins.setSetting(name,key,value)`；
  反向 `zilt/settings` 的 `get`/`set`/`all` 结果统一为**单行紧凑 JSON**
  （修复了 `all` 曾用 pretty 输出导致插件侧按行分帧悬挂的问题）。
- 菜单：Host 注册表 + `plugin:<name>:<id>` → `<name>.<command>` 路由；Windows、
  Linux GTK3/GTK4、macOS 原生 app/tray 菜单；点击统一 detach worker，不在 UI 线程
  调用插件；退出前等待 worker。

### 3.2 分发与官方插件（v0.8.3）

- registry v2：`version: 2` 输出；v1 读取兼容；v2 强校验重复插件/版本、categories、
  `repo`、`checksum`（`sha256:`+64 hex）、严格 `min_zilt`、`sandbox`、权限数组。
- `supportsZilt(current, minimum)` 硬门槛；`resolveRepo` 支持本地目录/URL 基准；
  `render` 确定性排序（插件名、semver 降序、categories/permissions 排序）。
- `zilt plugin publish <dir> [--out <file>] [--registry <path>]`：完全离线；repo 取既有
  registry 条目或 `git origin`；rev 取 HEAD；checksum 哈希 **git HEAD 的干净检出**
  （避免 Windows autocrlf 造成的工作树 CRLF 差异）；`--registry` 要求版本严格递增。
- `plugin add` 支持 40 位 sha rev（全量 clone + checkout），修复 registry 安装失败。
- 递归发现：`plugin list` 与 TS 绑定生成都会递归扫描 `plugins/**`，跳过 `.git` /
  `node_modules`，按 manifest 名去重。
- 官方插件：`github`（3 命令）、`llm`（chat）、`rss`（RSS/Atom）、`backup`
  （create/list）；无外部依赖，网络/文件只走 `zilt/http` / `zilt/fs`；
  密钥只从 `GITHUB_TOKEN` / `ZILT_LLM_API_KEY` 等环境变量读取。
- `scripts/test-official-plugins.mjs`：mock host 覆盖全部命令、鉴权头/URL 编码、
  RSS/Atom 解析、backup 路径拒绝与归档、源码守卫。

### 3.3 文档与 CI（v0.8.4）

- `src/tools/gen_plugin_api.zig` + `zig build gen-plugin-api` /
  `zig build check-plugin-api`；生成 `docs/PLUGIN_API.md`（manifest v2、运行时 API、
  反向 RPC、菜单/设置契约、权限沙箱矩阵、registry v2/publish、官方插件索引、
  v0.9 冻结候选）。
- 文档同步：README 当前状态、PLUGINS（菜单/设置/registry/官方插件、移除过时的
  "HTTP 阻塞 reader" 描述）、ROADMAP（v0.8.2–v0.8.4 交付 + v0.9 候选）、
  THREAT_MODEL（T8.11–T8.17）、SECURITY_CHECKLIST（I1–I10）。
- `scripts/plugin-v2-e2e.mjs`：跨平台脚手架/check/publish/registry 断言/search/info/
  add/verify/篡改/重复版本/min_zilt 负例 + headless 设置 E2E。
- CI：Windows、Linux GTK4、Linux GTK3、macOS 接入 `check-plugin-api`、官方插件测试、
  plugin-v2 E2E，并断言 `[plugin-menu] platform=... location=... ok=true`。
- 版本：`src/project.zig` 与 `build.zig.zon` 均升到 `0.8.4`；绑定与 API 文档重新生成。

## 4. 验证状态

### 4.1 本地已验证（Windows，2026-12-03）

```text
zig build test                                  exit 0
zig build                                       exit 0
zig build -Doptimize=ReleaseFast                exit 0
zig build gen                                   exit 0（6 个插件绑定）
zig build gen-plugin-api                        exit 0
zig build check-plugin-api                      exit 0（与生成器一致）
node scripts/check-runtime-js.mjs               exit 0（zilt 0.8.4）
node scripts/test-wml.mjs                       exit 0
node scripts/test-official-plugins.mjs          exit 0
node scripts/plugin-v2-e2e.mjs                  exit 0
ZILT_REQUIRE_TSC=1 node scripts/check-plugin-ts.mjs exit 0（7 个文件）
git diff --check                                exit 0
```

补充本地证据：

- macOS 交叉编译检查：`zig build test -Dtarget=aarch64-macos -Dtest-compile-only=true` exit 0。
- headless 手工回环：`__zilt.plugins settings/setSetting`、`demo.settingsAll/settingsSet`
  在 0.8.4 产物上通过；`settings.json` 原子落盘与重启读取通过。
- `plugin publish` 本地 E2E：v2 字段、checksum、同版本拒绝、min_zilt 门槛均通过。

### 4.2 尚未在本地验证（CI 门禁）

- Linux GTK3 / GTK4 原生菜单构建、运行与点击探针（Windows 主机无法执行）。
- macOS AppKit 原生菜单/托盘运行与点击探针。
- bwrap / sandbox-exec 的实际执行路径。
- 三平台 CI 的实际 job 结果（提交后触发）。

### 4.3 约束与已知边界

- 工作树为未提交状态；未创建 commit / tag / Release。
- 插件代理仍是**协作式边界**；`sandboxMode` 如实上报。
- 设置不是 secret store；官方插件密钥只从环境变量读取。
- `plugin publish` 的 checksum 以 git HEAD 干净检出为准；非 git 目录回退为工作树哈希。

## 5. 相关文档

- 生成 API 参考：`docs/PLUGIN_API.md`
- 插件开发指南：`docs/PLUGINS.md`
- 威胁模型：`docs/THREAT_MODEL.md`
- 安全清单：`docs/SECURITY_CHECKLIST.md`
- 路线图：`docs/ROADMAP.md`
- 设计与细化：`docs/DESIGN_v0.7.7-v0.8.md` §3.7
