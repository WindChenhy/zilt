# v0.7 设计：第三方插件生态 + 分发面收口

> 制定：2026-11-29。定位：v0.7 是「生态收尾」——补 Zilt 相对 Tauri 的最大结构缺口
> （第三方可扩展），同时把三平台分发渠道收齐。基线：v0.6.5（f0d3d10，v0.6 功能面已收口）。
> 决策（2026-11-29 用户拍板，D13）：加载机制=**进程外**（ADR_v0.7_plugin_loading.md）；
> 分发=**git-based**；分发渠道=**Windows ARM64 + macOS App Store 都做**；H19=**最小实验探针**。
> 对标：Tauri 2.12.x（~30 官方插件 / tauri add / permissions）/ Wails v3.1（services）。
> 文化沿用：一个切片一个主题 + 全链路验收；平台差异显式文档化；实施允许实测微调。

---

## 0. 范围总表（用户 2026-11-29 拍板的三组）

| 组 | 内容 | 主题 |
|---|---|---|
| 1 | 插件生态：manifest / 加载 / 生命周期 / 插件 ACL / `zilt add` / `plugin new` / 分发 | 唯一「大」缺口，主线 |
| 2 | Windows ARM64 + macOS App Store（按实际分发渠道取舍：两项都做） | 分发渠道 |
| 3 | H19 浏览器扩展（实验探针）、`deepLink.parsed` 类型化、WebView2 离线安装 | 小项收尾 |

## 1. 插件模型（spec）

### 1.1 manifest（`zilt-plugin.json`）

```jsonc
{
  "name": "sqlite",               // 全局唯一，[a-z][a-z0-9-]*
  "version": "1.0.0",             // semver（flavor_merge.validateSemver 同款）
  "description": "...",
  "platforms": ["windows", "linux", "macos"],   // 缺失平台 → 插件禁用 + 文档化
  "entry": {                       // 插件可执行入口（相对插件根）
    "windows": "bin/sqlite-plugin.exe",
    "linux": "bin/sqlite-plugin",
    "macos": "bin/sqlite-plugin"
  },
  "provides": {                    // 对前端暴露的面（宿主据此路由 + ACL 校验）
    "commands": ["query", "execute", "migrate"],  // 前端调用名 = "sqlite.query"
    "events": ["sqliteChanged"]                  // 插件可发出的事件
  },
  "subscribes": ["windowMoved"],   // 插件订阅的宿主事件（MCP notification 转发）
  "permissions": {                 // 插件自身需要的能力（经宿主代理，deny 优先）
    "fs": ["appData/**"],          // scope 语法与 capability DSL 同款
    "http": ["https://localhost/*"]
  }
}
```

规则：manifest 未知字段报错（防漂移）；`provides.commands` ∩ 应用 `deny_commands` → 拒绝
装载并日志；`permissions` 只能收窄不能放大（宿主侧 scope 校验仍是真实执行点）。

### 1.2 进程外协议（MCP stdio 子集）

- 宿主为 MCP **客户端**（复用 `src/zilt/mcp.zig` 的 JSON-RPC 形态；新增 client 侧）：
  spawn 插件 entry → `initialize`（协议版本 + 能力协商）→ `tools/list`
  （宿主校验 tools 与 manifest `provides.commands` 一致，多出即拒绝）→ 按需 `tools/call`。
- 插件→宿主：MCP notification 转事件（`pluginEvent`，载荷经 manifest `provides.events` 白名单）。
- 宿主→插件：`subscribes` 内的宿主事件经 notification 转发（受限面，超集丢弃）。
- 生命周期：懒启动（首个命令触达）→ 空闲超时回收（默认 120s，可配）→ 应用退出时全量
  `on_drop`（SIGTERM + 宽限 2s → SIGKILL）。stderr 直通 zilt.log（`[plugin:<name>]` 前缀）。

### 1.3 ACL 集成（deny 优先，三层收口）

1. `deny_commands/deny_events` 先于一切（既有语义不变，`sqlite.*` 通配也拦）。
2. 插件装载校验：manifest `provides` vs `deny` 冲突 → 拒绝装载。
3. 运行时：前端 invoke `plugin.method` → dispatch 查「插件命令表」→ capability ACL
   （`commands: ["sqlite.*"]` 形态，glob 匹配复用 `fs_api.globMatch`）→ 转发插件。
   插件自身的 fs/http 请求 → 宿主代理执行点（scope 校验在宿主，插件不持资源）。

### 1.4 配置

```zig
Config.plugins = .{
  .{ .source = "git:owner/sqlite-plugin", .rev = "v1.0.0" },  // git-based（zilt add 落地）
  .{ .path = "plugins/local-x" },                            // 本地开发态
};
```

## 2. 工具链与分发

- **`zilt plugin new <name>`**：脚手架产出可构建插件（manifest + 入口 + 权限声明 +
  Node/Zig 模板二选一 + README）。
- **`zilt add <owner>/<repo>`**：git clone（浅克隆 + `--rev`）到 `<app>/plugins/<name>` →
  读 manifest → 权限注入提示（应用 capability 增补片段打印，不静默改用户文件）→
  `Config.plugins` 增行提示。零托管：分发物就是 git 仓库；后续可叠加静态 registry 索引
  （不建中心服务）。
- **`zilt plugin check`**：manifest 校验 + tools/list 一致性 + 权限面打印（CI 可消费）。

## 3. 分发面

- **Windows ARM64**：`zig build -Dtarget=aarch64-windows-gnu` 交叉构建 + NSIS/zip 产物 +
  CI 矩阵 job + WebView2 ARM64 运行时验证（ Evergreen on ARM64 已支持；
  `WebView2Loader.dll` arm64 取自官方 SDK NuGet，沿用 v0.3.2 提取方法）。
- **macOS App Store**（v0.7.4 实现）：`ZILT_MAS=1` → Universal `.app` + App Sandbox
  entitlements（`app-sandbox` / `network.client` / 相机/麦克风 / 用户选择文件）+
  `productbuild` pkg（`ZILT_MAS_APP_IDENTITY` / `ZILT_MAS_INSTALLER_IDENTITY`，缺省未签名
  供 CI）+ `ITSAppUsesNonExemptEncryption=false`；能力降级矩阵与提交清单见
  [MACOS_MAS.md](MACOS_MAS.md)（fs 任意路径→用户选择；shell.spawn/插件/自更新器在
  sandbox 不可用，主分发渠道仍是 GitHub + DMG）。**前置依赖**：Apple 开发者账号
  （用户侧提供）；本切片交付「可提交的 pkg + 合规文档」。
- **WebView2 离线安装**（v0.7.3 实现为四模式）：`ZILT_WEBVIEW2_MODE=download|embed|offline|skip`
  ——download 下载官方安装器（ARM64 用通用 bootstrapper `linkid=2124703`）、embed 把
  `ZILT_WEBVIEW2_INSTALLER` 指向的离线安装器嵌入 setup.exe（`$PLUGINSDIR`，store 不压缩）、
  offline 从 setup.exe 同目录查找 per-arch `MicrosoftEdgeWebView2RuntimeInstallerX64/ARM64.exe`、
  skip 完全跳过；兼容开关 `ZILT_WEBVIEW2_OFFLINE=1` ≡ embed。安装时检测无运行时 →
  静默安装 → 失败提示（offline 模式提示补齐安装器）。
- **deepLink.parsed 类型化**：codegen 为 `deepLink` 事件载荷补 `parsed` 结构类型
  （`{ argv0, command?, flags: Record<string,string|boolean>, args: string[] }`，与 H20
  解析器逐字段对齐 + 单测锁定）。
- **H19 最小实验探针**：WebView2 WebExtensions COM 面探测（Environment QI 实验接口）+
  本地 unpacked 扩展加载 demo + 边界文档，**advisory 不进硬门禁**（R4：上游未稳定）。

## 4. 切片（工程量递增）

| 切片 | 主题 | 交付 |
|---|---|---|
| v0.7.0 | 插件核心 | manifest 解析/校验 + MCP client + 进程外加载/懒启动/回收 + 命令路由进 dispatch + ACL 三层 + 生命周期 + 冒烟（回环插件）+ 单测 |
| v0.7.1 | 工具链与分发 | `zilt plugin new` / `zilt add` / `zilt plugin check` + 权限注入 + git-based 约定 + E2E |
| v0.7.2 | 试点与文档 | store/sql 插件化试点（保留内置默认）+ 插件开发指南 + 权限模型文档 |
| v0.7.3 | Windows 分发面 | ARM64 交叉构建 + CI 矩阵 + WebView2 ARM64 + 离线安装集成 + deepLink.parsed 类型化 + H19 探针（advisory） |
| v0.7.4 | macOS App Store | sandbox 能力降级矩阵 + entitlements + pkg 产物 + 合规清单（依赖开发者账号侧） |

## 5. 验收链（每切片沿用 v0.6 口径）

1. `zig build test`（单测：manifest 解析/ACL 三层/路由/生命周期）+ `zig build` 全绿。
2. 冒烟：v0.7.0 起新增插件回环检查（demo 插件 → invoke 往返 → ACL 拒绝路径）。
3. E2E：`zilt add` → 构建 → 装载 → 命令往返 + 权限注入断言；`zilt plugin check` CI 门禁。
4. 三平台单测/冒烟全量回归（0 失败 0 泄漏）；ARM64 job 产物 ELF machine 断言。
5. MAS：`productbuild` 产物 + sandbox 降级矩阵文档化（CI 无签名证书时 advisory）。

## 6. 风险

- **R-0.7a（已关闭→转化为设计）**：加载机制 = 进程外（ADR）。
- **R-0.7b 插件信任边界**：权限三层收口（§1.3）+ 插件不持资源句柄 + 威胁模型 v0.6.4
  文档增补插件章节。
- **R-0.7c 生态冷启动**：solo 维护 → 先试点 + demo 插件 + 开发指南，不追插件数量。
- **R-0.7d MAS sandbox**：App Sandbox 与 fs/shell/插件子进程的冲突面需逐项降级矩阵；
  若某能力不可降级 → 文档化「MAS 版能力受限」，主分发渠道仍为 GitHub + DMG。
- **R-0.7e H19 上游未稳定**：advisory 探针不进硬门禁。
