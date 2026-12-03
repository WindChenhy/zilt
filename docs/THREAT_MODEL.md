# Zilt 威胁模型（v0.6.4 安全自查）

> 制定：2026-11-29（v0.6.4「性能/安全加固」切片，DESIGN_v0.5-v0.7_roadmap.md §2.2）。
> 定位：**内部自查**（决策 D-0.6.4：solo 维护，对标 Tauri 外部审计项做自审，外审为弹性项）。
> 方法：按信任边界枚举攻击面 → 逐项对照缓解措施与**证据**（单测/冒烟/E2E 名称）→ 残余风险显式记录。
> 配套逐项核对表见 [SECURITY_CHECKLIST.md](SECURITY_CHECKLIST.md)（每条带实现位置与验证证据）。
> 基线：v0.6.3。本文描述的是 v0.6.4 时点的实际实现，不是目标状态；v0.7.6 增补 B8
>（插件进程 ↔ 宿主）与 R-8。

## 0. 系统概述与假设

Zilt 是基于系统 WebView 的桌面 GUI 框架：前端（HTML/JS）运行在 WebView2（Windows）/ WebKitGTK（Linux）/
WKWebView（macOS）中，通过 `window.zilt.invoke/emit` 与 Zig 后端通信。后端持有原生能力（文件系统、网络、
shell、窗口、托盘、更新器等），前端代码可能是：

- 应用作者自己的代码（可信，随应用分发、经资产服务注入）
- 应用作者引入的第三方前端库（半可信——供应链风险的接收端，见 B6）
- **远程页面**（`webviews.create` 加载任意 URL / 应用导航到外部源——不可信）

安全模型的中心问题是：**不可信前端不得触达未经授权的原生能力**；以及**本机其他进程不得伪造合法输入**。

引擎假设（与 Wails/Tauri 相同的立场）：WebView 引擎自身的沙箱与渲染进程隔离由上游负责（WebView2
浏览器进程沙箱 / WebKitGTK WebProcess 隔离），Zilt 不重复实现，但负责「能力发放」层。

## 1. 信任边界

| # | 边界 | 两侧 | 跨界通道 |
|---|---|---|---|
| B1 | 页面 ↔ 框架 IPC | 前端 JS（任意来源） ↔ Zig dispatch | `invoke`（可隔离密封）/ `emit` / `channel` / 二进制 IPC（SharedBuffer / evaluate base64） |
| B2 | 框架 ↔ OS 资源 | dispatch 命令 ↔ fs/http/shell/sql/store | capability scope 校验后的系统调用 |
| B3 | 应用 ↔ 第三方内容 | 应用 origin ↔ 导航/iframe/新窗口/外链 | 导航白名单、权限请求、NewWindow 策略 |
| B4 | 更新链 ↔ 本机执行 | 更新服务器（HTTP） ↔ updater staging/替换 | HTTPS 下载 + ed25519 清单验签 + staging 原子替换 |
| B5 | 本机其他进程 ↔ 应用 | 任意本机进程 ↔ 单实例/深链入口 | 第二实例参数（WM_COPYDATA / argv）→ 首实例 |
| B6 | 构建/分发 ↔ 运行时 | 构建期配置（flavor/capabilities） ↔ 运行时 | 编译期嵌入的资产与安全配置 |
| B7 | 自动化/无头面 ↔ dispatch | MCP 客户端 / 浏览器（server 模式） ↔ 同一 dispatch | headless HTTP（仅 127.0.0.1）/ WS 会话 / MCP stdio |
| B8 | 插件进程 ↔ 宿主 | 第三方插件子进程 ↔ plugin_host / 宿主代理 | MCP stdio 行协议 + 反向 `zilt/fs`/`zilt/http` + 事件面（v0.7.6） |

## 2. 攻击者画像

| 画像 | 能力 | 目标 | 对应边界 |
|---|---|---|---|
| A1 恶意/被攻破前端 | 在页面上下文执行任意 JS（XSS、被引第三方库投毒、远程页面本身恶意） | 越权调用原生命令、读取任意文件、逃逸数据目录 | B1/B3 |
| A2 本机低权限进程 | 与应用同用户权限的本机代码（不能直接读应用私有数据以外的内容） | 伪造单实例参数/深链注入、篡改应用数据与更新 | B5/B4 |
| A3 网络中间人 | 应用所在网络上的监听/篡改（无 HTTPS 的更新源、远程页面内容） | 投放恶意更新包、篡改远程内容 | B4 |
| A4 恶意更新服务器/被攻破 CDN | 控制更新清单或产物 | 持久化任意代码执行 | B4 |
| A5 构建期注入者 | 能影响构建配置/依赖（供应链上游） | 经 flavor/资产/依赖夹带行为 | B6 |
| A6 本机自动化调用者 | 能连 127.0.0.1 的 MCP/WS 端口的本地进程 | 经 headless 面越权 dispatch | B7 |
| A7 恶意/被攻破插件（v0.7.6） | 插件进程内任意代码（与宿主同用户权限） | 读任意文件、访问任意网络目标、伪造事件/命令 | B8 |

## 3. 威胁与缓解对照

### B1：页面 ↔ 框架 IPC

| 威胁 | 缓解 | 证据 |
|---|---|---|
| T1.1 不可信来源调用命令 | `security.allowed` 先验**来源信任**（`isTrustedSource`：`file:`/`data:`/`blob:` 一律不可信，非 http(s) 必须显式登记 `app_schemes`）再查 capability；远程 origin 只在 capability 显式声明 `remote_origins` 时放行 | `src/zilt/security.zig:113,122`；测试 "capabilities deny by default..." / "应用自有 scheme 是一等来源" |
| T1.2 来源伪装（lookalike/凭据注入） | origin 解析拒绝控制字符/反斜杠/`@`/`%`、端口必须显式匹配（`https://zilt.app:444` ≠ 默认 443）、大小写归一 | security.zig:54-96；测试 "origins reject lookalikes credentials and unsafe schemes" |
| T1.3 deny 名单被 capability 覆盖 | `deny_commands`/`deny_events` **先于**任何 capability 匹配（deny 优先） | security.zig:124-127；测试断言 `*` capability 下 deny 仍生效 |
| T1.4 窗口间越权（子窗口/远程窗口拿主窗口权限） | capability 按 `windows` 标签匹配；事件回读按 `receive_events` 独立授权 | security.zig:130-138；测试 "separate origins windows and directions" |
| T1.5 invoke 载荷伪造（同进程其他 JS 上下文冒充） | isolation 模式（opt-in）：invoke 经随机 origin 隔离 iframe（`ziltiso://<session-random>/`）持钥签名——纯 JS HMAC-SHA256 + canonical JSON（键序递归排序）+ **nonce 防重放**（512 槽环形缓存）；明文 invoke 一律拒绝 | `src/zilt/isolation.zig:47-104`；冒烟 `c-iso`（明文伪造必拒）；node 跨实现 E2E（签名与 node crypto HMAC 逐字一致 + 篡改敏感） |
| T1.6 二进制通道帧篡改/重放 | 帧带 FNV-1a32 校验和，不符即 `onclose('checksum')`；事件通道天然经 ACL + isolation 密封 | ipc.zig:700-740 单测；冒烟 `c-bchan` 16KB 逐字节比对 |
| T1.7 SharedBuffer 载荷在回调外继续使用 | 引擎语义（缓冲在事件返回后失效）由 runtime 桥同步消费并回传 checksum | ipc.zig:2040-2080；冒烟 `c-binipc` |
| T1.8 通道控制帧泄漏进应用回调 | credit 控制帧在 runtime 内终态处理（v0.6.4 修复：无界通道此前会 fall through 到文本 onmessage 回调 undefined） | ipc.zig runtime（v0.6.4）；`scripts/test-wml.mjs` + `check-runtime-js.mjs` 门禁；bench 探针 128 帧连发复现后修复 |
| T1.9 原型链篡改劫持 `window.zilt` | `freeze_prototype`（opt-in）冻结 `window.zilt` 与内建原型 | security.zig:29-30；冒烟 `c-acl2` 覆盖冻结 |

### B2：框架 ↔ OS 资源

| 威胁 | 缓解 | 证据 |
|---|---|---|
| T2.1 fs 越权路径（绝对路径/`..`/盘符/UNC/NTFS ADS/NUL） | 所有 fs 路径相对 scope 根解析：`isSafeRelative` 拒绝逃逸段 + `joinChecked` 归一化分隔符后再次拒绝 PathEscape；scope 授权（`fs:<root>/**` glob）+ 运行时授权合并 | `src/zilt/fs_api.zig:88-132`；测试 "join normalizes separators and rejects escape" 等 |
| T2.2 scope 文本匹配与真实路径的缝隙 | scope 匹配是**文本层**（`matchScopeBody` 尾部 `*` 前缀语义、目录前缀、glob），路径安全是 **fs_api 层**（真实解析+逃逸拒绝）——两层各司其职，契约由单测锁定 | security.zig:174-192 + fs_api.zig 测试；SECURITY_CHECKLIST 逐条核对 |
| T2.3 shell 任意命令 | shell scope 按 `argv[0]`（程序名）精确匹配，非前缀（`shell:git` 不放行 `powershell`） | security.zig:174-192 测试 "shell:git vs powershell" |
| T2.4 http 越权目标 | http scope（含 ws/wss）URL 前缀匹配；`http:https://api.example.com/*` 不放行 evil.example | 同上测试 |
| T2.5 敏感数据落盘明文 | store 加密（opt-in）：Windows DPAPI（`dpapi:` 前缀，当前用户作用域）/ Linux libsecret（`secret:` 前缀，真密钥环）；混合形态兼容（无前缀值原样读） | v0.3.5/v0.4.2；冒烟 `c-dpapi`/`c-secret` 物理取证（store.json 含前缀、明文不在磁盘） |
| T2.6 SQL 注入面 | 参数化查询（参数直传原生值）；migrate 事务化失败整体回滚 | v0.1.17/v0.1.22 headless E2E |
| T2.7 响应头/CSP 注入 | `validateHeaders` 拒绝 CRLF/NUL 注入 + 保留头覆盖（CSP/Content-Type 等由框架控制） | security.zig:194-203；测试 "headers reject injection" |

### B3：应用 ↔ 第三方内容

| 威胁 | 缓解 | 证据 |
|---|---|---|
| T3.1 导航逃逸（页面把 WebView 导到恶意站） | 导航策略：仅应用 origin/dev origin/显式 `navigation_origins` 白名单放行；其余按 `external_links`（deny/系统浏览器/allow）；`javascript:` 等非 web URL 一律 deny | security.zig:104-110；测试 "navigation policy..." |
| T3.2 新窗口绕过 | NewWindowRequested 三策略（deny/同窗口/新窗口）由应用声明 | v0.1.9；冒烟覆盖 |
| T3.3 敏感权限滥用（摄像头/麦克风/地理等） | 权限请求默认 **deny**，应用逐类 opt-in（`PermissionKind`，含 other_sensors）；Linux ask 询问框 | v0.1.9/v0.3.15；冒烟覆盖 |
| T3.4 自定义协议面滥用 | 应用协议处理器只服务应用注册的 scheme；导航类请求全链可达但经导航策略；fetch/XHR 的 scheme 白名单是引擎侧限制（文档化） | v0.3.2/v0.3.8 文档化条目 |
| T3.5 远程页面拿本地 IPC | 默认 `isolation`（远程页面禁 IPC）语义 + capability `remote_origins` 显式白名单才放行 | security.zig allowed()；README 远程内容边界 |

### B4：更新链

| 威胁 | 缓解 | 证据 |
|---|---|---|
| T4.1 更新包被篡改/投放 | ed25519 清单验签（公钥编译期/CLI 注入）+ 下载 staging + 原子替换；签名工具链 `zilt-keygen`/`zilt-sign`/`zilt-diff` | v0.1.15/v0.3.17；更新器 E2E（Linux CI 差分更新步骤） |
| T4.2 差分补丁构造越界写 | patch 块对齐修复（v0.3.19）+ 应用时长度/边界校验 | patch.zig 测试；差分更新 E2E（CI） |
| T4.3 坏更新导致应用不可用 | 健康确认（新 exe 存活 ≥N 秒且退出码 0）+ 失败 `rollbackToBackup`（Windows helper / Linux `--zilt-restart` helper 同语义） | v0.1.15/L7；演练回滚测试 |
| T4.4 更新提示骚扰/降级攻击 | skipVersion（单版本覆盖式持久化）+ channel（stable/beta）分离 | v0.3.4；`updater.info()` 冒烟 |

### B5：本机其他进程

| 威胁 | 缓解 | 证据 |
|---|---|---|
| T5.1 第二实例参数伪造（任意进程 SendMessage/argv 冒充合法深链） | `single_instance_key`（opt-in）：WM_COPYDATA 载荷升级 `zilt1\|<nonce>\|<hmac>\|<payload>` HMAC-SHA256 密封形态，明文/篡改一律丢弃；macOS `$TMPDIR` flock、Linux 单实例锁 | v0.3.16 G22 seal/open 五组单测（含深链 URL 含 `\|` 的定长解析修复 v0.3.19）；冒烟第二实例转交 |
| T5.2 应用数据目录篡改 | 数据目录按 app_id 命名空间（flavor 可分离）；敏感值 DPAPI/密钥环加密（见 T2.5） | v0.6.0b 身份投影；c-secret |
| T5.3 深链参数注入命令 | 深链只作为 `deepLink` 事件载荷转发应用（框架不执行）；H20 解析面只做结构化分类 | v0.1.6/v0.4.0 H20 |

### B6：构建/分发

| 威胁 | 缓解 | 证据 |
|---|---|---|
| T6.1 flavor 配置注入意外字段 | RFC 7396 合并引擎语义固定（对象递归/数组替换/null 删除）；`flavors` 表唯一性 + `extends` 循环/重复 app_id 显式报错；semver 校验 | v0.6.0a-c 单测；flavor_merge validateSemver |
| T6.2 capability 清单与实现漂移 | 构建期生成 capabilities.json + 契约测试「清单 ⊆ 后端 @hasDecl」（L8）；`zig build gen` 同步刷新 | v0.3.19/v0.4.0 L8 |
| T6.3 资产嵌入被调包 | 内容寻址资产表（重算两次确保 capability 清单进入 exe）；gzip 预压缩嵌入 | README 验收链；`zig build` 断言 |
| T6.4 第三方前端库投毒（供应链） | **框架侧不设防**（见 §5 残余风险 R-1）；CSP/hash（`cspHash`）提供内联脚本白名单机制，应用可用 'sha256-…' 锁定已知脚本 | security.zig:204-209；测试 hash 稳定 |

### B7：自动化/无头面

| 威胁 | 缓解 | 证据 |
|---|---|---|
| T7.1 本机任意进程连 headless 端口越权 dispatch | headless/server 仅绑定 **127.0.0.1**（定位内网/本机桥）；TLS 明确不内置（D8：外层反代承担）；能力面与 GUI dispatch 相同（受 capability ACL 约束的同一链路） | headless.zig:10；mcp.zig:15 |
| T7.2 MCP 工具面越权 | MCP 工具级 ACL（HTTP+stdio+resources+prompts） | v0.1.19/MCP 能力 |
| T7.3 server 模式 WS 会话串扰 | 每会话独立路由 + 迟到 emit 墓地（上限 16 槽不销毁）；服务端帧无掩码（RFC 6455 正确性） | v0.3.7/v0.3.13 修复记录；python/浏览器 E2E 双会话独立路由断言 |
| T7.4 WebDriver 面滥用 | `ZILT_AUTOMATION=1` env 门（默认关）；automation 视图经 `is-controlled-by-automation` 构造属性创建 | v0.2.9/v0.6.3 |

### B8：插件进程 ↔ 宿主（v0.7.6）

| 威胁 | 缓解 | 证据 |
|---|---|---|
| T8.1 恶意插件绕过宿主代理直接访问文件/网络 | **不设防**：同用户权限子进程，代理是协作式边界（R-8）；需 OS 级沙箱才可阻断 | 显式文档（PLUGINS §4/§6）；不在 v0.7.6 范围 |
| T8.2 经 `zilt/fs` 越权读文件 | 宿主三层校验：`Scope.fromName` → `isSafeRelative`（`..`/绝对路径/盘符/冒号/NUL）→ `scope/path` 命中 manifest `permissions.fs` glob；读写 32 MiB 上限 | `plugin_host.zig` 单测 "zilt/fs 拒绝集" / "write base64 解码 + 上限"；Windows/Linux/macOS 冒烟 allow+deny |
| T8.3 经 `zilt/http` SSRF/任意目标 | 仅 http(s)；完整 URL 命中 `permissions.http` glob；方法白名单；请求/响应 8 MiB、超时 ≤15s、重定向关闭；宿主异常一律结构化错误 | 单测 "zilt/http 授权 + 响应形状 + 超时/体上限"；本地 echo E2E（allow+deny） |
| T8.4 插件伪造事件（冒充宿主/其它插件） | 事件名必须 ∈ manifest `provides.events`；只转 JS `pluginEvent`（不进入 Zig 事件分发 / 不触发命令） | `plugin_host.parsePluginEvent` 白名单单测；冒烟双向事件（emit/windowMoved 回显） |
| T8.5 插件命令冒充/未声明工具 | `provides.commands` 白名单 + `tools/list` ⊆ provides 装载校验 + `deny_commands` 装载/调用两层 | v0.7.0 冒烟 `c-plugin`（demo.hack → NotProvided） |
| T8.6 插件协议帧洪泛/超长行 | reader 队列上限 8 行（丢最旧）；单行上限 48 MiB；调用超时 10s；空闲回收 120s；退出 SIGTERM→kill | `plugin_host.zig` `readLineAlloc` 单测；lifecycle 日志 |
| T8.7 插件 stdout 注入宿主请求 | 宿主只按 JSON-RPC 帧解析；反向请求 method 白名单（fs/http），未知 method 回 `MethodNotFound`；响应 id 只回给发起行，不执行插件代码 | `buildProxyResponse` 单测（未知 method / 畸形帧） |
| T8.8 供应链：装了被篡改/替换的插件（v0.7.7） | `plugins.lock.json` 记录 manifest/树 sha256 + 权限快照；`plugin verify` 重算并比对（篡改/缺文件/权限漂移均失败）；`update` 权限变化需 `--yes`，落位走可回滚替换 | `plugin_lock.zig` 单测（树哈希确定性/排除/篡改）；`dev-plugin-e2e.sh` §1–§3 |
| T8.9 registry 被投毒（v0.7.7） | registry 仅提供元数据；配置 `ZILT_PLUGIN_REGISTRY_PUBKEY` 后**强制 ed25519 验签** `registry.json.sig`，验签失败拒绝使用；未配公钥只提示「未验证」；registry 里的权限不自动信任（安装前打印 + 非空需 `--yes`）；`checksum` 落位前校验 | `plugin_registry.zig` 验签单测；`dev-plugin-e2e.sh` §5 |
| T8.10 插件崩溃风暴/资源耗尽（v0.7.7） | 1s/2s/4s 退避 + 5 分钟窗口内 3 次上限 → `disabled`（后续调用 Unavailable，需显式 restart）；崩溃/重启/禁用三事件可观测 | `shouldRestart` 单测；`dev-plugin-e2e.sh` §6（连续 kill → disabled） |
| T8.11 设置存储：路径遍历 / schema 炸弹 / 半截写（v0.8.2） | 插件名/键名白名单；`settings.json` 固定在 `<appData>/plugins/<name>/`；schema 子集编译期限深/限类型；文件 64 KiB、单值 16 KiB、128 键、数组 256 项；临时文件 + 原子替换；损坏 JSON 拒绝加载且不覆盖 | `plugin_settings.zig` 单测（默认值不落盘/越界/原子写/损坏文件）；`dev-plugin-e2e.sh` §10 |
| T8.12 设置被当作 secret store 误用（v0.8.2） | 文档显式声明「设置不是 secret store」；官方插件密钥只从环境变量读取；设置/日志/结果不落密钥 | PLUGINS §2.2/§7；`test-official-plugins.mjs` 断言 LLM 输出不含密钥 |
| T8.13 菜单 id 伪造 / 命令路由越权（v0.8.2） | 菜单 id 限定 `plugin:<name>:<id>`；点击只经 `Host.resolveMenuCommand` 解析到 `<name>.<command>`；命令必须在 `provides.commands`；禁用插件不出现在菜单；未知 id 忽略 | `plugin_host.zig` 菜单注册表单测；三平台 `[plugin-menu]` 冒烟标记 |
| T8.14 菜单点击阻塞 UI / 重入（v0.8.2） | 点击只做解析 + 复制字符串，阻塞的 `Host.invoke` 交给 detached worker；退出前等待 worker；平台侧菜单重建在 GTK/主线程或 Win32 消息线程执行 | 三平台 backend 单测 + 冒烟；Windows `TrackPopupMenu` 嵌套消息延迟重建 |
| T8.15 registry v2：元数据投毒 / 路径逃逸 / 降级安装（v0.8.3） | v2 强校验 checksum（`sha256:`+64 hex）、严格 `min_zilt`、sandbox/categories/permissions；`min_zilt` 是硬门槛；相对 `repo` 只按 registry 基准解析（绝对/盘符/URL 原样）；publish 离线且要求版本严格递增 | `plugin_registry.zig` v2 单测（重复项/格式/门槛/解析/确定性渲染）；本地 publish E2E |
| T8.16 官方插件绕过代理直连（v0.8.3） | 官方插件只允许 `zilt/http` / `zilt/fs`；静态源码守卫拒绝 `fetch`/`node:http(s)`/`node:fs`/`child_process`；manifest 权限最小化（GitHub/LLM 固定 API 前缀，RSS `https://**`，backup `appData/**`） | `scripts/test-official-plugins.mjs`（命令面 + mock host + 源码守卫） |
| T8.17 沙箱 argv 包装回归（v0.8.2 修复） | 装载期检测到的 bwrap / sandbox-exec 包装**实际应用到 spawn argv**；Windows Job Object 路径保持不变；`sandboxMode` 与真实执行路径一致 | 沙箱单测（argv 形态）；三平台 E2E 读取 `state.json` 的 `sandboxMode` |

## 4. 密码学使用清单

| 用途 | 算法 | 实现 | 备注 |
|---|---|---|---|
| invoke 密封签名 | HMAC-SHA256 | isolation.zig（JS 纯实现 + Zig std.crypto 同构） | 密钥 = `isolation.key_hex`（32 字节），会话随机 origin |
| 单实例载荷密封 | HMAC-SHA256 | 复用 isolation 基建（G22） | 密钥 = `single_instance_key`（64 hex） |
| 更新清单验签 | Ed25519 | zilt.updater + keygen/sign 工具 | 公钥内置/CLI 注入 |
| 完整性校验（通道帧） | FNV-1a32 | ipc.zig | **非安全校验**——只防传输损伤/拼接错误，不防主动攻击者（主动攻击者可重算）；安全面由密封层承担 |
| 二进制 IPC 契约校验 | 字节和 + checksum | builtin.zig fillBinaryPayload | 同上，跨语言契约测试 |
| CSP 脚本白名单 | SHA-256（'sha256-…'） | security.zig cspHash | 引擎侧执行 |

不使用：自研密码学原语；无随机的确定性 nonce；MD5/SHA1。

## 5. 残余风险（显式记录，不假装不存在）

| # | 风险 | 立场 | 触发条件/缓解 |
|---|---|---|---|
| R-1 | 供应链：应用作者引入的前端依赖在运行时任意执行 | 文档化——框架无法区分「作者有意」与「依赖投毒」；Tauri/Wails 同立场 | 应用侧用 CSP + `cspHash` 锁定脚本、锁定 `navigation_origins`/`remote_origins` |
| R-2 | `dev_relaxed` 放行仅靠构建模式判定（`builtin.mode == .debug`）+ dev_url 存在 | 可接受——Release 构建恒 false；文档化 | 发布一律 Release（CI release job 用 ReleaseFast） |
| R-3 | headless/server/MCP 无 TLS | 决策 D8（不重开）：本机/内网桥 + 外层反代承担 TLS | 部署层 nginx/caddy；不暴露公网 |
| R-4 | FNV-1a32 通道校验和防损伤不防攻击 | 密封层（B1）承担真实性；文档化语义 | 需要「防篡改」的场景走 isolation 密封 |
| R-5 | AppImage 随包 WebKit 时沙箱取决于发行版构建（Ubuntu 无 bwrapinfo → WebKit 静默无沙箱） | L3 实测记录：E2E 显式探测 `SANDBOX_SUPPORT/SANDBOX_ACTIVE` | 高安全场景用发行版包（deb/rpm 走系统 WebKit 与其沙箱） |
| R-6 | 单实例未配置 key 时参数明文转发 | opt-in 文档化：暴露深链/多实例面时必须配置 `single_instance_key` | doctor/README 提示 |
| R-7 | 外部安全审计未做 | D-0.6.4：内部自查（本文 + 清单）；外审为弹性项（资金/协调） | 若进入更大规模分发再评估 |
| R-8 | 插件宿主代理是**协作式边界**：插件进程与宿主同用户权限，可绕过 `zilt/fs`/`zilt/http` 直接 syscall | 明确声明（PLUGINS §4/§6.1），不得宣称"已隔离"；`sandboxMode` 如实上报 `cooperative`/`job`/`bwrap`/`sandbox-exec` | 只安装可信插件；v0.8.0 起 `auto` 尽力加 OS 限制（Windows Job Object 仅资源；Linux bwrap / macOS sandbox-exec 含 FS/网络隔离），`strict` 在能力不足时拒载；MAS 下不运行插件 |

## 6. 明确不设防（超范围声明）

- **引擎内核漏洞**：WebView2/WebKitGTK/WKWebView 自身 0day——上游责任，Zilt 跟随版本更新。
- **OS 层攻击**（键盘钩子、内存读取同用户进程、物理访问）：超出 WebView 框架威胁模型。
- **应用业务逻辑漏洞**（前端 XSS 的业务后果）：框架提供 CSP/白名单工具，不替应用写安全代码。
- **服务端 TLS**（D8 决策维持）与**浏览器扩展加载**（H19 弹性位未排期）。

## 7. 变更记录

- 2026-12-03 v0.8.2–v0.8.4：B8 增补 T8.11–T8.17（设置存储/密钥边界、菜单路由与 UI 派发、
  registry v2 供应链门槛、官方插件代理约束、沙箱 argv 包装回归）；R-8 维持"协作式边界"，
  补充 registry `min_zilt` 硬门槛与官方插件最小权限立场。
- 2026-12-02 v0.8.1：运行时权限（allow/prompt/deny + `plugin-acl.json` 持久化 + remember/revoke）；
  prompt 30s 超时拒绝；无 UI（headless）按策略兜底（`ZILT_PLUGIN_PERMISSIONS`）。T8.2/T8.3 的
  "manifest glob 命中即放行"升级为"manifest glob × 运行时策略/授权"两级。
- 2026-12-02 v0.8.0：沙箱档位（off/auto/strict + manifest `sandbox: required`）；Windows Job Object、
  Linux bwrap、macOS sandbox-exec 的降级/拒载规则与 `sandboxMode` 上报；R-8 更新为"auto 尽力而为、
  strict 才阻断"，并显式记录 Windows strict 在 AppContainer 实装前不可用。
- 2026-12-01 v0.7.7：B8 增补 T8.8（lockfile/verify 供应链完整性）、T8.9（registry 验签 +
  权限不自动信任 + checksum）、T8.10（崩溃监督退避/禁用）；R-8 补充 `sandboxMode` 如实上报。

- 2026-11-30 v0.7.6：新增 B8（插件进程 ↔ 宿主）边界与 A7 攻击者画像；登记 T8.1–T8.7
  （代理三层校验 / http 目标与限额 / 事件白名单 / 协议帧）；残余风险 R-8 明确
  "代理是协作式边界，不等于隔离"。
- 2026-11-29 v0.6.4：初版——七条信任边界 × 六类攻击者画像 × 30+ 威胁条目，全部条目带实现位置
  与测试/冒烟证据；顺手修复 T1.8（channel credit 控制帧泄漏进无界通道 onmessage，bench 探针实测暴露）。
