# Zilt v0.8.2–v0.8.4 实施进度与变更说明

> 状态日期：2026-12-03
> 起点版本：v0.8.1（基线提交 `357f870da483b2c01299c66b869034ccd5e8e52d`）
> 发布版本：v0.8.5（tag `v0.8.5` → `7023ee9`；v0.8.4 → `a038eaa` 的补丁）
> 发布边界：**已提交、已 push、已打 tag、Release 由 tag CI 的 `Sign & Release` job 发布**。

## 1. 结论摘要

任务台账 Task 1–12 已全部实现，tag **v0.8.4** 已推送，三平台 CI 全绿
（Windows / Linux GTK4 / Linux GTK3 / Linux arm64 QEMU / Windows ARM64 / 打包
+macOS）。

一句话：**v0.8.2–v0.8.4 的功能、文档、生成器与 CI 接线已完成并发版；
发布过程中发现并修掉的 7 个缺陷见 §3.4。**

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

### 3.4 发布期修复（2026-12-03，提交 → 全绿的过程）

功能代码写完并不等于能发版——首次推送后 CI 连续暴露出 7 个真实缺陷，逐个修完才拿到
全绿。它们都不在 Task 1–12 的描述里，但都在 v0.8.4 的交付范围内：

| # | 现象 | 根因 | 修复 |
|---|---|---|---|
| 1 | GTK3/GTK4 构建失败：`expected optional type, found 'bool'` | `resolveMenuCommand(...) catch return false orelse return false`——`orelse` 优先级高于 `catch`，被解析成 `catch (return false orelse …)` | 加括号 |
| 2 | macOS 构建失败（两处） | F1–F24 的 `0xF704 + (n-1)` 在 u8 上求值溢出；Zig 0.17 无 `std.Thread.sleep` | 先落 u16 再 `@intCast` 到 u21；改用 `sys.sleepMs(1)` |
| 3 | Linux 单测 `libsecret` 全挂（`StoreFailed`） | libsecret ≥ 0.21 对 **NULL schema** 直接断言失败；`secret_password_lookup_sync` 被多声明了 `collection` 参数，`&err` 被顶进变参当属性名 | 用 `secret_schema_new` 建 ad-hoc schema；修正签名并补 NULL 终结符；无密钥环服务时按 SKIP |
| 4 | `demo.settingsAll` 让 headless 进程**段错误**（Linux/macOS CI，WSL 复现） | headless 每连接线程栈只有 512 KiB，Debug 下内建 JSON 解析 + 设置反向 RPC 往返打穿栈 | `sys.threadStackSize(4 MiB)` |
| 5 | 插件一 spawn 就死：macOS `SIGABRT`、Linux `exit 1` | 「沙箱文件存在 ≠ 可用」：macOS 15.8 runner 的 sandbox-exec 一带 profile 就 `Abort trap 6`；runner 的 bwrap 建 netns 后配 loopback 失败（`RTM_NEWADDR: Operation not permitted`） | `detect()` 用生产同款包装器真跑一次最小命令，失败降级 `cooperative` 并如实上报 `sandboxMode` |
| 6 | GTK3 冒烟 `bwrap: Can't chdir to …` | bwrap 按参数顺序挂载：先 `--bind` 插件目录（在 `/home/runner/…` 下）再 `--tmpfs /home` 把它盖掉 | 调整顺序（tmpfs 先）；v0.8.0 起 `wrapArgv` 只是生成包装、`Host.start` 未调用，该 bug 一直被掩盖 |
| 7 | GTK3 冒烟 `bwrap: execvp node: No such file or directory` | runner 的 node 在 `/opt/hostedtoolcache/…`，沙箱只绑了 `/usr` 等系统目录 | 只读绑定 `/opt`、`/usr/local`；并按 PATH 解析解释器，绑其目录并把 argv[0] 换成绝对路径 |

顺带修掉的发版一致性问题：`create-zilt-app` 的 package 版本仍停在 0.8.1，
`check-templates` 门禁直接拦下（两处必须一起发版）。

### 3.5 v0.8.5 补丁（2026-12-03）

v0.8.4 发布后，一次 docs-only 提交的 GTK3 job 又抓到一个**真实崩溃**：插件菜单探针
在插件刚好退出时调用 `host.invoke` → `writeLine` 对 `inst.child.?.stdin.?` 空解包 →
主进程 `Abort (core dumped)`（exit 134）。也就是说：**任何插件在菜单命令执行期间挂掉，
都会把整个应用带走**。

修复：`writeLine` / `readerMain` / `stderrMain` 改为显式判空，返回
`error.PluginNotRunning`；菜单 worker 只记录一条命令失败日志。版本升到 0.8.5
（`project.zig` / `build.zig.zon` / `create-zilt-app` 三处同步，绑定与
`PLUGIN_API.md` 重新生成）。

同一轮 tag CI 又抓到第二个抖动：GTK3 上 `demo.settingsSet` **间歇性 CallTimeout
（正好 10s）**。`settings_lock` 的临界区覆盖 `settings.json` 的文件读写，而它是纯自旋锁
——在 1–2 vCPU 的 runner 上会把持锁线程饿死（活锁）。Zig 0.17 已移除
`std.Thread.Mutex`（只剩需要 `Io` 的 `std.Io.Mutex`），因此就地实现 `yieldLock`：
短自旋 64 次后 `sched_yield` 让出。`settings_lock` 与每插件 `write_lock`
（临界区同样是管道 I/O）一并换掉；纯内存临界区仍用 `spinLock`。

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

- macOS **应用**交叉编译：`zig build -Dtarget=aarch64-macos` exit 0（此前只跑
  `test -Dtest-compile-only`，漏掉后端代码——发布期 macOS 两处编译错误正是从这里补上的）。
- WSL（Ubuntu 24.04，GTK3 + GTK4 双栈）：
  - `zig build -Dgtk=gtk3` / `-Dgtk=gtk4` 各 25/25 步成功，`ldd` 分别命中
    `libgtk-3`/`webkit2gtk-4.1` 与 `libgtk-4`/`webkitgtk-6.0`；
  - `scripts/linux/dev-smoke.sh` 两栈各 98/98 通过，且 `zilt.log` 有
    `[plugin-menu] platform=linux location=app|tray ok=true`；
  - `node scripts/plugin-v2-e2e.mjs` 连续 5 轮全绿（修复栈溢出后）。
- headless 手工回环：`__zilt.plugins settings/setSetting`、`demo.settingsAll/settingsSet`
  在 0.8.4 产物上通过；`settings.json` 原子落盘与重启读取通过。
- `plugin publish` 本地 E2E：v2 字段、checksum、同版本拒绝、min_zilt 门槛均通过。

### 4.2 CI 复核结果（tag `v0.8.4` → `a038eaa`）

- push 运行 `47145764707`（Windows 单测/冒烟/E2E、Linux GTK4、Linux GTK3、
  Linux arm64 QEMU、Windows ARM64 交叉与原生、打包）**全绿**；
- macOS 运行 `47145764614`（arm64 + x86_64：单测、插件 v2 检查、原生菜单/托盘冒烟、
  打包）**全绿**；
- tag 运行 `47149966929` 复用同一提交，**全绿**并发布 Release **v0.8.4**：
  `Zilt-0.8.4-x64-setup.exe` + `Zilt-0.8.4-x64.zip`。

v0.8.5 补丁（见 §3.5）的复核：

- push CI `47339905542`（Windows / Linux GTK4 / GTK3 / arm64 QEMU / ARM64 交叉+原生 /
  打包）与 macOS `47339905672` **全绿**；
- tag `v0.8.5` 重推到 `7023ee9`（原 `3910fc9` 的 tag 运行在 GTK3 上红、未发 Release，
  先取消再重打），tag CI `47343289891` **全绿**并发布 Release **v0.8.5**（Latest）：
  `Zilt-0.8.5-x64-setup.exe` + `Zilt-0.8.5-x64.zip`。

### 4.3 约束与已知边界

- 插件代理仍是**协作式边界**；`sandboxMode` 如实上报。
- 沙箱可用性是**运行时实测**的结果，同一份二进制在不同宿主上可能报
  `bwrap` / `sandbox-exec` / `cooperative` 三种值（CI runner 多为 `cooperative`）。
- 设置不是 secret store；官方插件密钥只从环境变量读取。
- `plugin publish` 的 checksum 以 git HEAD 干净检出为准；非 git 目录回退为工作树哈希。

## 5. 相关文档

- 生成 API 参考：`docs/PLUGIN_API.md`
- 插件开发指南：`docs/PLUGINS.md`
- 威胁模型：`docs/THREAT_MODEL.md`
- 安全清单：`docs/SECURITY_CHECKLIST.md`
- 路线图：`docs/ROADMAP.md`
- 设计与细化：`docs/DESIGN_v0.7.7-v0.8.md` §3.7
