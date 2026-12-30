# 安全模型与权限 ACL 实战

Web 技术栈桌面应用最大的攻击面是「页面里的任意脚本（包括 XSS 注入或第三方 npm 依赖）都能调用原生后端」。Zilt 默认的原则是**拒绝优先（fail-closed）**：未在 ACL 中显式允许的命令、事件发送与事件接收一律拒绝。

## 1. `Capability`：按窗口和来源精细授权

项目 `src/app_config.zig` 中的 `security.Options` 包含一组 `capabilities`，每个 `Capability` 结构体有 8 个字段（均来自 `src/zilt/security.zig`）：

```zig
pub const Capability = struct {
    name: []const u8,
    windows: []const []const u8 = &.{"main"},     // 作用的窗口 label 列表
    local: bool = true,                          // 是否作用于本地应用来源
    remote_origins: []const []const u8 = &.{},   // 额外放行的远程 origin（如 "https://docs.example.com"）
    commands: []const []const u8 = &.{},         // 可调用的命令名（支持 "*"）
    events: []const []const u8 = &.{},           // 允许 emit 发出的事件名
    receive_events: []const []const u8 = &.{},   // 允许 on 订阅接收的事件名
    scopes: []const []const u8 = &.{},           // 资源级范围（fs/shell/http pattern）
};
```

### 多窗口最小权限示例

假设你的主窗口需要完整功能，但一个弹出的「关于」窗口只需要关闭自己和打开官网链接，**不要给所有窗口都配 `"*"`**：

```zig
const zilt = @import("zilt");

const security: zilt.security.Options = .{
    .csp = "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'", // 收紧 CSP
    .external_links = .system_browser, // 外链默认 .deny！改成用系统浏览器打开更安全
    .capabilities = &.{
        .{
            .name = "main-full",
            .windows = &.{"main"},
            .commands = &.{ "greet", "login", "readNote", "__zilt.store", "__zilt.window" },
            .events = &.{ "frontendLog" },
            .receive_events = &.{ "menu", "hotkey", "updateInfo", "updateStaged" },
            .scopes = &.{
                "fs:appData/**",
                "fs:documents/*.txt",              // 只允许 Documents 下的 txt 文件
                "http:https://api.example.com/*",  // 只允许指定 API 域名
                "shell:git",                       // 允许拉起 git 子进程
            },
        },
        .{
            .name = "about-limited",
            .windows = &.{"about"}, // 只给 label 为 "about" 的窗口
            .commands = &.{ "__zilt.window" },
            .receive_events = &.{},
        },
    },
};
```

**命令通配符说明**：模板里 `.commands = &.{"*"}` 是为了本地开箱即用方便而放开的。发布给最终用户前，强烈建议收敛为显式命令列表（自定义命令写函数名；内置 API 的底层路由名形如 `"__zilt.store"`、`"__zilt.fs"`、`"__zilt.window"`——它们同样占 `commands` 名单）。

## 2. `security.Options` 全局安全项

| 字段 | 默认值 | 作用与实战建议 |
|---|---|---|
| `csp` | `null` | 注入页面的 Content-Security-Policy 字符串。生产环境建议禁掉 `'unsafe-eval'`，按需收紧 |
| `headers` | `&.{}` | 给自定义协议响应附加额外 HTTP 头（`Header{ .name, .value }`） |
| `navigation_origins` | `&.{}` | 允许页面内跳转（top navigation）的目标 origin 白名单 |
| `external_links` | **`.deny`** | 外部链接策略：`.allow` / `.system_browser` / `.deny`。**默认拒绝**；希望用户点链接跳到系统浏览器请显式设为 `.system_browser` |
| `capabilities` | `&.{}` | 上面的 Capability 数组 |
| `deny_commands` | `&.{}` | **显式拒绝名单，优先级高于任何 capability 授权**（例如紧急禁用某危险命令） |
| `deny_events` | `&.{}` | 显式拒绝的事件名，同样优先于授权 |
| `dev_relaxed` | `false` | 开发放宽开关；正式打包构建请保持 `false` |
| `freeze_prototype` | `false` | 运行时冻结 `window.zilt` 及 `Object`/`Array`/`Function` 等内置原型，防恶意脚本做原型链污染（推荐开启） |
| `app_schemes` | `&.{}` | 应用自有自定义 scheme 白名单；`file:`、`data:` 默认一律不被视为合法本地源 |

## 3. 资源 Scope：命令能调 ≠ 什么文件都能读写

只写 `.commands = &.{"*"}` 不足以安全地开放文件与网络。Zilt 对 `fs`、`shell`、`http` 三类敏感资源提供**资源级 scope** 校验，规则如下（对照 `src/zilt/security.zig` 实现）：

1. **Scope 语法**：统一是 `"类别:模式"` 字符串：
   - 文件系统：`"fs:appData/**"`、`"fs:documents/**"`、`"fs:documents/*.md"`（`documents`、`desktop`、`downloads` 等对应 `fs` 的 scope 根目录）
   - 子进程 / Shell：`"shell:git"`（按可执行程序名/模式匹配）
   - HTTP 网络：`"http:https://api.example.com/*"`（按 URL 前缀通配符匹配）
2. **何时进入 scope 强制模式**：只要满足任一条件——① 编译期任一 capability 声明了非空 `scopes`；② 存在运行时用户授权——**所有** `fs` / `http` / `shell` 相关资源访问就开始检查 scope，不再无条件放行。
3. **合并规则**：编译期 `scopes` 与运行时持久化授权取**并集**——运行时的 `grant` 是在收紧白名单之外做增量放行，而不是覆盖。

### 前端读写文件被 `PermissionDenied` 拒绝怎么办？

典型原因：代码写了 `window.zilt.fs.read('note.txt', 'documents')`，但 capability 的 `scopes` 里没有 `"fs:documents/**"`（或文件不在允许范围）。两种解法：
- 静态方案（推荐发行版用）：在 `app_config.zig` 的 `scopes` 加上 `"fs:documents/*.txt"`。
- 动态授权方案（适合编辑器类「用户选了哪个文件就允许读哪」）：前端通过 `window.zilt.acl` 弹权限让用户确认后授权，授权记录持久化保存在 `<appData>/acl.json`，重启后依然有效：

```js
// 查看运行时授权列表
const grants = await window.zilt.acl.list();

// 授予某类资源的访问规则（kind = 'fs' | 'shell' | 'http'）
await window.zilt.acl.grant('fs', 'documents/**');

// 撤销一条规则
await window.zilt.acl.revoke('fs', 'documents/**');
```

## 4. Isolation Pattern（隔离模式）

Zilt 的 Isolation 对齐 Tauri 的安全隔离设计：把真正的业务前端放进一个 **随机 origin 的沙箱 iframe** 中，跨边界发送的 `invoke` 在隔离上下文里用 **WebCrypto AES-256-GCM** 加密签名后封装成 `{n, s}` 密封包，Zig 后端解密校验通过才执行分发——**明文 invoke 会被直接拒绝**。这样即使外层壳页面或中间 iframe 被注入恶意脚本，也无法直接伪造后端命令调用。

开启方式（在 `src/main.zig` 的 `zilt.Config` 中）：

```zig
// key_hex 必须是 64 个 hex 字符（32 字节密钥）。应用自行安全生成并妥善保管，
// 不要把固定密钥硬编码进公开仓库（开发测试可用 zilt-keygen 或随机生成 32 字节 hex）。
.isolation = .{ .key_hex = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff" },
```

同时 `Config.security.isolation` 与 `isolation` 选项协同工作（模板 `app_config.zig` 的 `flavor.security` 也可按 flavor 控制）。注意：开启后跨 iframe 消息加密有少量开销，前端自身的 `window.zilt.invoke` 会自动走 `isoSeal` 流程，业务代码无需改动。

## 5. 插件沙箱与运行时权限策略

如果你的应用装载第三方进程外插件，`zilt.Config` 有两个专门的安全旋钮：

| 配置 | 取值与默认 | 含义 |
|---|---|---|
| `plugin_sandbox` | `.auto`（默认）/ `.off` / `.strict` | `.auto` = 平台尽力而为（施加资源限制，平台支持时加文件系统/网络隔离），不破坏现有插件；`.strict` = 平台沙箱能力不足就**拒绝装载该插件**（安全要求高的环境推荐） |
| `plugin_permissions` | `.allow`（默认，兼容旧版）/ `.prompt` / `.deny` | 插件权限审批策略。装载第三方插件建议设为 `.prompt`：敏感操作向用户弹授权请求 |

CI、headless 或打包测试环境可用环境变量 `ZILT_PLUGIN_PERMISSIONS`（值 `allow` / `prompt` / `deny`）覆盖 `plugin_permissions`，避免自动化测试卡在弹窗上。用户授权持久化在 `<appData>/plugin-acl.json`。

前端可结合 `window.zilt.plugins.permissions.*` 管理插件权限（`list` / `respond` / `grant` / `revoke`），用法见 [插件体系](/guide/plugins)。

## 6. 安全披露与审计状态

- 未修复漏洞**严禁**发公开 Issue、Discussion 或 PR，请走 [GitHub 私有 Security Advisory](https://github.com/WindChenhy/zilt/security/advisories/new)（详见 [SECURITY.md](https://github.com/WindChenhy/zilt/blob/main/SECURITY.md)）。
- **诚实边界**：Zilt 已完成内部深度安全审计并归档报告（`docs/security/`），但**独立第三方认证外审尚未委托执行**；对合规审计有硬性要求的场景请将此纳入评估。
