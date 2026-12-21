# v0.12.x 验收清单（2026-12-21）

> 对应 [`ROADMAP.md`](ROADMAP.md) 的 v0.12.x 表（0.12.0–0.12.5）。
> 纪律：只勾选有**命令输出 / CI 断言 / 单测**证据的项；模拟器 / emulator CI 可验证的移动端项正常验收，
> 需 macOS / Linux / iOS 真机验证的项不纳入本清单。

## 通用门禁（每个切片完成时都要过）

- [ ] `zig build test --summary all` 全绿（含新增单测；本机宿主平台限制导致的既有用例除外，需注明）
- [ ] `zig build` / `zig build check-docs` / `zig build check-governance` / `zig build check-plugin-api` 通过
- [ ] `node scripts/check-runtime-js.mjs`、`node scripts/test-wml.mjs` 通过
- [ ] `zig build mobile-ios-lib` 编译并通过（static archive 允许未解析符号；真实链接由 iOS CI 验证）
- [ ] `zig build mobile-android-lib` 编译并通过（需 Android NDK；本机缺 NDK 时注明并由 CI 验证）
- [ ] `git diff --check` 无空白错误；文档能力计数 / 清单 / §2.8 边界同步
- [ ] 提交信息给出新能力、错误名与验收命令

## 0.12.0 移动端 SQL

**功能**
- [ ] `interface.zig`：`.sql` 加入 `ios_capabilities` / `android_capabilities`，从移动端 `must_not_have` 移除，`must_have` 增加 `.sql`
- [ ] iOS：`window.zilt.sql.query / execute / migrate` 可用（系统 SQLite；`runSqlOp` 接入 `systemEntry`；缺库 / 打开失败 → `SqliteFailed`）
- [ ] Android：`window.zilt.sql.query / execute / migrate` 可用（Kotlin 侧 `SQLiteDatabase` + typed 绑定；错误统一映射 `SqliteFailed`）
- [ ] 语义对齐桌面：`query` 返回行数组 JSON、`execute` 返回 `{changes,last_id}`、`migrate` 事务化并写 `PRAGMA user_version`，失败回滚
- [ ] 沙盒边界：仅应用可写路径可用（越界由 OS 拒绝 → `SqliteFailed`）；与桌面一致不新增 SQL 能力级 ACL
- [ ] iOS 链接：`ios/build.sh`、`ios/project.yml` 增加 `-lsqlite3`；Android 依赖仅系统 `android.database.sqlite`（无新外部依赖）

**验证**
- [ ] 单测：SQL 错误映射 / 参数序列化 / `SqliteFailed` 契约
- [ ] 模拟器 / emulator CI：断言 `sql` API 注入并完成建表 → 插入（带参数）→ 查询 → 事务迁移 → 关闭
- [ ] 文档：README 平台表 iOS/Android 26→27、移动端对等 27、`docs/ZILT.md` §2.4 矩阵 / §2.8 / §6.4 同步；`check-docs` 绿

## 0.12.1 移动端 WebSocket

**功能**
- [ ] `interface.zig`：`.websocket` 加入两端清单（27→28），移出 `must_not_have`
- [ ] 两端 `window.zilt.ws.connect / send / close` 可用（帧协议与桌面同语义，事件 `wsEvent {id, kind, data, binary, code, err}`）
- [ ] `wss` 证书 / 明文策略对齐 `http`：iOS ATS、Android `CleartextNotAllowed`；`insecure_tls` 不支持
- [ ] 关闭码 / 错误传播 / 连接清理与桌面一致

**验证**
- [ ] 单测：消息/关闭事件 JSON 映射与帧层回归
- [ ] 模拟器 / emulator CI：本地回环 echo 连接 → 发送 → 收到消息 → 关闭成功
- [ ] 文档：平台计数 28、矩阵 / §2.8 / §6.4 / README 同步；`check-docs` 绿

## 0.12.2 移动端消息对话框

**功能**
- [ ] 新增异步 `window.zilt.mobile.dialog.message / confirm / ask`（返回 Promise；不桥接同步 `dialog_fn`，避免主线程死锁）
- [ ] iOS：`UIAlertController`（主线程）；Android：`AlertDialog`（主线程）；按钮 / 取消 / 默认值 / 输入校验
- [ ] `interface.zig` 不登记 `.dialog`（保持桌面同步语义不撒谎）；`docs/ZILT.md` §2.8 写明异步面
- [ ] 错误码：参数非法 / 无宿主 → 明确错误，不挂起 Promise

**验证**
- [ ] 单测：action 分派 / 参数校验 / 结果 JSON 形状
- [ ] 模拟器 / emulator CI：message / confirm / ask 结果与取消路径（自动点按或原生回调路径）
- [ ] 文档：§6.4 / §2.8 同步

## 0.12.3 原生插件窗口上下文

**功能**
- [ ] iOS C ABI：命令回调携带调用方 `UIViewController` 上下文（window_id / context），按调用 webview 路由
- [ ] Android JNI：命令回调携带调用方 `Activity` 上下文与 window_id；宿主按调用 webview 路由
- [ ] 旧 ABI / 旧签名保留兼容 shim（旧插件不破坏）
- [ ] `nativePlugins.invoke` 从发起窗口取得上下文，主线程派发

**验证**
- [ ] 单测：上下文结构 / 旧 ABI 兼容回归
- [ ] 模拟器 / emulator CI：原生插件收到非空上下文且 window_id 匹配、UI 线程标记正确
- [ ] 文档：§6.4 / §6.9 / ROADMAP 边界同步

## 0.12.4 可复用库 I：Zig 包 + 插件 SDK

**功能**
- [ ] 共享层抽为独立 Zig 包（`packages/` + `build.zig.zon`）：`http_shared` / `ws_std` / `sqlite_ffi` / 插件协议与宿主代理（框架经包依赖复用）
- [ ] 官方 TS 插件 SDK：类型化 `zilt/fs` / `zilt/http` / `zilt/settings` 反向 RPC 客户端、manifest 生成 / 校验、`zilt-plugin.test.json` 运行器
- [ ] Zig 插件 SDK：MCP stdio 行协议 + 宿主事件框架
- [ ] `zilt plugin new --ts|--zig` 模板（保留默认模板）

**验证**
- [ ] 独立示例工程仅依赖 Zig 包即可编译并通过单测（不依赖桌面壳）
- [ ] TS / Zig SDK 模板 mock-host 测试通过；`npm pack` 产物校验
- [ ] 模板一致性检查（`scripts/check-templates.mjs`）通过；文档同步

## 0.12.5 可复用库 II：SQL 驱动抽象

**功能**
- [ ] `sql.zig` 定义驱动接口（连接 / 参数绑定 / 事务 / 结果集）；SQLite 内置驱动
- [ ] `sql` 参数新增可选 `engine`（缺省 `sqlite`，向后兼容）
- [ ] 新增可复用 MySQL / PostgreSQL 驱动包（动态加载或纯协议；驱动缺失 / 连接失败 → 明确错误，不静默降级）
- [ ] 桌面三端 + 移动两端共享同一契约；`interface.zig` / §2.4 / README 边界同步

**验证**
- [ ] SQLite 全量单测 + 移动 CI 回归
- [ ] MySQL / PostgreSQL 协议 / 连接失败路径单测；可选环境 e2e（不阻塞 CI）
- [ ] 文档同步；`check-docs` / `check-governance` 绿

## 不在本清单（按约定忽略）

- 需 macOS / Linux / iOS **真机验证**的能力：macOS 更新器差分 / `auto_restart`、macOS/Linux 桌面文件关联、
  macOS / 移动端 WebView profile、跨平台二进制 IPC、各平台真机行为验收、远程推送真机验收
- 社区 / 多语言文档 / 公共插件市场运营
- 独立外部安全审计（排在 0.13.6，最后）
