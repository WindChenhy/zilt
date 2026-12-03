# Zilt 安全自查清单（v0.6.4 基线 + v0.8 插件平台增补）

> 配套 [THREAT_MODEL.md](THREAT_MODEL.md)（威胁 → 缓解映射）。本表是**逐项核对表**：
> 每条 = 安全需求 + 实现位置 + 验证证据 + v0.6.4 核对结论。对标 Tauri 外部审计关注的维度
> （iframe 加固 / fs·http scope / CSP / 导航白名单 / 原型冻结 / 密封与防重放 / 更新链完整性）。
> 状态：✅ 已核对（证据可复现）｜⚠️ 带条件（残余风险 R#，见威胁模型 §5）。

## A. IPC 授权面（capability ACL）

| # | 需求 | 实现 | 证据 | 状态 |
|---|---|---|---|---|
| A1 | 默认拒绝：无 capability 的来源/命令一律拒绝 | `security.allowed` 无匹配返回 false | security.zig 测试 "capabilities deny by default" | ✅ |
| A2 | deny 名单优先于 capability 授权 | deny_commands/deny_events 先行检查 | 同测试 `*` capability + deny 用例；冒烟 `c-acl`/`c-acl2` | ✅ |
| A3 | 来源信任判定拒绝 file:/data:/blob: | `isTrustedSource` 仅 http(s) + 显式 `app_schemes` | 测试 "应用自有 scheme 是一等来源" | ✅ |
| A4 | origin 解析抗 lookalike（子域/凭据/反斜杠/端口） | parseOriginPolicy 逐项拒绝 | 测试 "origins reject lookalikes..." | ✅ |
| A5 | 窗口/方向（command/event/receive_event）三维隔离 | capability windows × Direction 匹配 | 同 A1 测试；`ctx.emitTo` 路由单测 | ✅ |
| A6 | 清单与实现不漂移（清单 ⊆ 后端 @hasDecl） | 构建期生成 + 契约测试（L8） | `zig build gen` + tools 测试 | ✅ |
| A7 | 运行时授权（grant/revoke）持久化且可撤销 | acl.json 落盘 + 跨进程生效 | v0.1.21 冒烟 `c-acl2`（拒绝→授权→读写→撤销→再拒绝） | ✅ |

## B. 资源 scope（fs / http / shell）

| # | 需求 | 实现 | 证据 | 状态 |
|---|---|---|---|---|
| B1 | fs 路径逃逸全拒绝（`..`、绝对路径、盘符、UNC、ADS、NUL） | fs_api `isSafeRelative` + `joinChecked` PathEscape | fs_api 测试（"join normalizes separators and rejects escape" 等） | ✅ |
| B2 | scope 未声明时 opt-in 语义不静默扩大 | `scopesDeclared` opt-in 判定（行为同 v0.1.16） | security.zig 测试 "scope opt-in and matching" | ✅ |
| B3 | scope glob 匹配（`*`/`**`/`?`）语义锁定 | matchScopeBody：尾部 `*` 前缀 / glob / 目录前缀 | 同上测试（documents/**、http URL、shell:git vs powershell） | ✅ |
| B4 | scope 匹配是文本层、路径安全是解析层——两层契约明确 | 分层实现 + 各自单测 | security.zig:174-192 + fs_api.zig:88-132 | ✅ |
| B5 | 运行时授权与编译期 scope 合并（deny 优先语义不变） | scopeAllowedWith | 测试 "runtime grants extend capability scopes" | ✅ |
| B6 | shell scope 按程序名精确匹配（非前缀包含） | matchScopeBody 精确分支 | 同 B3 测试（`shell:git` 不放行 `powershell`） | ✅ |

## C. 内容安全（CSP / 导航 / 权限）

| # | 需求 | 实现 | 证据 | 状态 |
|---|---|---|---|---|
| C1 | CSP 可配置且框架保留头不被应用覆盖 | `Options.csp` + validateHeaders ReservedHeader | 测试 "headers reject injection and CSP hash is stable" | ✅ |
| C2 | 响应头注入（CRLF/NUL）拒绝 | validateHeaders 逐字符校验 | 同上 | ✅ |
| C3 | 内联脚本白名单机制（hash） | `cspHash` 'sha256-…' | 同上（空串 hash 向量锁定） | ✅ |
| C4 | 导航白名单 + 外链策略（deny/系统浏览器） + `javascript:` deny | `navigation()` | 测试 "navigation policy..."；冒烟覆盖 | ✅ |
| C5 | 隔离 iframe 加固（isolation pattern）：持钥签名 + 防重放 + canonical JSON | isolation.zig：随机 origin + HMAC-SHA256 + 512 槽 ReplayCache + 键序递归排序 | 冒烟 `c-iso` 明文伪造必拒；node 跨实现 E2E（篡改敏感 + 重放拒绝） | ✅ |
| C6 | 原型冻结防 `window.zilt` 篡改 | freeze_prototype（opt-in） | 冒烟 `c-acl2` | ✅ |
| C7 | 敏感权限默认拒绝、逐类 opt-in | PermissionKind 策略（media/geolocation/other_sensors…） | v0.1.9/v0.3.15 冒烟 | ✅ |
| C8 | DevTools 发布面默认关闭（release 构建） | Settings（v0.1.10）| 文档化条目；driver/自动化显式开 | ✅ |

## D. 数据与机密

| # | 需求 | 实现 | 证据 | 状态 |
|---|---|---|---|---|
| D1 | store 可加密落盘（Windows DPAPI / Linux libsecret），明文不出现在磁盘 | `store_encrypted` → `dpapi:`/`secret:` 前缀，混合形态兼容 | 冒烟 `c-dpapi`/`c-secret` 物理取证 | ✅ |
| D2 | SQL 参数化（无字符串拼接 SQL 面） | 参数直传原生值 | v0.1.17 headless E2E（建表/四类型/过滤） | ✅ |
| D3 | 数据目录按 app_id 命名空间隔离（flavor 分离身份） | v0.6.0b 身份投影 | beta overlay 实测（headless app_id / 数据目录） | ✅ |
| D4 | WebView 分区/无痕隔离（cookie/storage 隔离） | partition / incognito | v0.1.17/v0.3.2 冒烟（localStorage 互不可见、user data 目录落盘） | ✅ |

## E. 更新链完整性

| # | 需求 | 实现 | 证据 | 状态 |
|---|---|---|---|---|
| E1 | 更新清单 Ed25519 验签（拒绝未签名/改包） | zilt.updater + keygen/sign/diff 工具链 | 更新器单测 + Linux CI 差分更新 E2E | ✅ |
| E2 | staging + 原子替换（半下载不落正式位） | stageUpdate/stageBytes | updater 单测（Windows stage 路径） | ✅ |
| E3 | 健康确认 + 失败回滚（新旧双向） | 健康确认 + rollbackToBackup（Win helper / Linux `--zilt-restart`） | L7 演练（人为让新 exe 退出 → 回滚） | ✅ |
| E4 | 差分补丁边界安全（块对齐 + 应用校验） | patch.zig | v0.3.19 块对齐修复测试；差分 E2E | ✅ |
| E5 | skipVersion + channel 降级面 | skipped.json + update.channel | v0.3.4 单测/冒烟 | ✅ |

## F. 本机边界与无头面

| # | 需求 | 实现 | 证据 | 状态 |
|---|---|---|---|---|
| F1 | 单实例参数密封（HMAC）防本机进程伪造 | single_instance_key → `zilt1\|nonce\|hmac\|payload` 定长解析 | v0.3.16 五组单测（明文/篡改/非法密钥全拒）+ v0.3.19 深链含 `\|` 修复 | ✅ |
| F2 | 未配置密封密钥时的明文转发——显式残余风险 | R-6 文档化（opt-in + doctor/README 提示） | THREAT_MODEL §5 R-6 | ⚠️ R-6 |
| F3 | headless/server/MCP 仅本机回环 | 绑定 127.0.0.1；TLS 外层反代（D8） | headless.zig:10 / mcp.zig:15；四端点 E2E | ⚠️ R-3（无 TLS，D8 决策） |
| F4 | server 会话隔离与协议正确性（无掩码服务端帧） | encodeFrameServer + 会话墓地 | v0.3.13 修复记录 + python/浏览器 E2E 双会话 | ✅ |
| F5 | MCP 工具面 ACL | 工具级 ACL + inputSchema 反射 | MCP E2E | ✅ |
| F6 | WebDriver/automation 默认关 | `ZILT_AUTOMATION=1` env 门 | v0.2.9；driver SKIP(3) 无 driver 时 | ✅ |
| F7 | runtime JS 变更过语法/行为门禁（防注入面回归） | check-runtime-js.mjs + test-wml.mjs | CI Windows job 步骤 | ✅ |

## G. 分发与构建

| # | 需求 | 实现 | 证据 | 状态 |
|---|---|---|---|---|
| G1 | flavor 合并语义固定（RFC 7396）+ 校验（extends 循环/重复 app_id/semver） | flavor_merge | v0.6.0a-c 单测（含 validateSemver 700-722） | ✅ |
| G2 | 资产与 capability 清单进入 exe（内容寻址重算） | build 两次构建断言 | README 验收链；`zig build` | ✅ |
| G3 | AppImage 随包 WebKit 的沙箱状态显式探测（不静默假绿） | `SANDBOX_SUPPORT/SANDBOX_ACTIVE` 探测 | L3 E2E（有 bwrapinfo 的发行版上采样 pid-ns/seccomp） | ⚠️ R-5 |
| G4 | 包签名工具链实签实校（deb `_gpgorigin` / rpm `--addsign`） | pack + sign 脚本 | dev-sign-e2e.sh 正反向对照 | ✅ |
| G5 | 供应链（前端依赖投毒）——框架侧工具面 + 残余风险 | CSP/cspHash/白名单工具 + R-1 文档化 | THREAT_MODEL §5 R-1 | ⚠️ R-1 |

## H. 密码学卫生

| # | 需求 | 实现 | 证据 | 状态 |
|---|---|---|---|---|
| H1 | 只用 std.crypto / 平台原语（无自研原语） | HMAC-SHA256 / Ed25519 / DPAPI / libsecret | THREAT_MODEL §4 | ✅ |
| H2 | 非安全用途的校验和（FNV-1a32/字节和）不冒充安全校验 | 文档化「防损伤不防攻击」 | R-4 + §4 备注 | ✅ |
| H3 | 隔离 nonce 有界防重放（512 槽环形） | ReplayCache | isolation.zig 测试 | ✅ |

## I. 插件平台 v2（v0.8.2–v0.8.4）

| # | 需求 | 实现 | 证据 | 状态 |
|---|---|---|---|---|
| I1 | manifest v2 严格校验（未知字段/菜单/settings/sandbox） | `plugin_manifest.parse` + Host 装载期 `validateSchema` | `zig build test`（manifest/settings 单测） | ✅ |
| I2 | 设置存储不越界、不半截写、不覆盖损坏文件 | `<appData>/plugins/<name>/settings.json` + 原子替换 + 上限 | `plugin_settings` 单测；`dev-plugin-e2e.sh` §10 | ✅ |
| I3 | 设置不是 secret store，密钥只走环境变量 | PLUGINS §2.2/§7；官方插件 env 读取 | `test-official-plugins.mjs` 密钥不出现在输出 | ✅ |
| I4 | 菜单点击只走宿主解析 + detached worker | `Host.resolveMenuCommand` + 平台 worker | 三平台 backend 单测；`[plugin-menu]` 冒烟标记 | ✅ |
| I5 | registry v2 checksum / min_zilt / sandbox / 权限强校验 | `plugin_registry.parse` v2 分支 | v2 单测（重复/格式/门槛/渲染） | ✅ |
| I6 | `plugin add/update` 的 min_zilt 硬门槛与 checksum 落位前校验 | `supportsZilt` + `checksumMatches` | registry 单测；本地 publish E2E | ✅ |
| I7 | 离线 publish 不联网、不推送、不改插件目录 | `cmdPublish` + `writeTextAtomic` | 本地 publish E2E（--out/--registry/同版本拒绝） | ✅ |
| I8 | 官方插件只经 `zilt/http` / `zilt/fs` | 源码守卫 + mock-host 测试 | `node scripts/test-official-plugins.mjs` | ✅ |
| I9 | 沙箱 argv 包装真正应用（不假报） | spawn 前 bwrap / sandbox-exec 包装 | 沙箱 argv 单测；`state.json` 的 `sandboxMode` | ✅ |
| I10 | 三平台 E2E 覆盖插件 v2（settings/menu/publish） | `scripts/plugin-v2-e2e.mjs` + CI jobs | CI `test` / `linux-test` / `linux-gtk3` / macOS | ✅ |

## 核对结论（v0.6.4）

- 42 项核对：**38 项 ✅（证据可复现）**，4 项 ⚠️（全部是**已拍板的决策性残余风险**：R-1 供应链立场、
  R-3 无 TLS=D8、R-5 发行版沙箱、R-6 未配置单实例密钥的 opt-in 语义），**0 项未实现或漂移**。
- 本轮自查顺手修复 1 个真实缺陷：channel credit 控制帧泄漏进无界通道 onmessage（H8/威胁模型 T1.8；
  bench 探针 128 帧连发实测暴露，runtime 修复 + `check-runtime-js`/`test-wml` 门禁复跑通过）。
- 外部审计（Tauri 经 Radically Open Security 模式）维持弹性项（R-7），本轮以内部自查交付。
