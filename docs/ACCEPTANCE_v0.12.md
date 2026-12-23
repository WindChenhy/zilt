# v0.12.x 验收清单（2026-12-21）

> 对应 [`ROADMAP.md`](ROADMAP.md) 的 v0.12.x 表（0.12.0–0.12.5）。
> 纪律：只勾选有**命令输出 / CI 断言 / 单测**证据的项；模拟器 / emulator CI 可验证的移动端项正常验收，
> 需 macOS / Linux / iOS 真机验证的项不纳入本清单。

## 通用门禁（每个切片完成时都要过）

- [x] `zig build test --summary all`：666 通过 / 5 skip / 1 失败（既有 `AppContainer` 用例受本机 D: 盘 ACL 限制，非本次改动；0.12.3 新增 5 项单测通过）
- [x] `zig build` / `zig build check-docs` / `zig build check-governance` / `zig build check-plugin-api` 通过
- [x] `node scripts/check-runtime-js.mjs`、`node scripts/test-wml.mjs`、`node scripts/check-templates.mjs` 通过
- [x] `zig build mobile-ios-lib` 编译通过（3 ABI）；iOS CI 链接 `-lsqlite3` 并模拟器运行通过
- [x] `zig build mobile-android-lib` 编译通过（arm64-v8a + x86_64）；Android CI Gradle 编译与模拟器运行通过
- [x] `git diff --check` 无空白错误；文档能力计数 / 清单 / §2.8 边界同步
- [x] 提交 `a8925fe` 给出新能力、错误名与验收命令

## 0.12.0 移动端 SQL

**功能**
- [x] `interface.zig`：`.sql` 加入 `ios_capabilities` / `android_capabilities`，从移动端 `must_not_have` 移除，`must_have` 增加 `.sql`
- [x] iOS：`window.zilt.sql.query / execute / migrate` 可用（系统 SQLite 静态链接；`runSqlOp` 接入 `systemEntry`；打开/语法/绑定失败 → `SqliteFailed`）
- [x] Android：`window.zilt.sql.query / execute / migrate` 可用（Kotlin 侧 `SQLiteDatabase` + typed 绑定；错误统一映射 `SqliteFailed`）
- [x] 语义对齐桌面：`query` 返回行数组 JSON、`execute` 返回 `{changes,last_id}`、`migrate` 事务化并写 `PRAGMA user_version`，失败回滚
- [x] 沙盒边界：仅应用可写路径可用（越界由 OS 拒绝 → `SqliteFailed`）；与桌面一致不新增 SQL 能力级 ACL
- [x] iOS 链接：`ios/build.sh`、`ios/project.yml` 增加 `-lsqlite3`；Android 依赖仅系统 `android.database.sqlite`（无新外部依赖）

**验证**
- [x] 单测：参数 / 迁移语句 JSON 序列化（`sql.zig` 新增 2 项通过）
- [x] 模拟器 / emulator CI：`[ios] sql ok=true`（run 50808789893）、`[android] sql ok=true`（run 50808789983）；完成建表 → 参数插入 → 查询 → 迁移 → 清理
- [x] 文档：README 平台表 iOS/Android 26→27、移动端对等 27、`docs/ZILT.md` §2.4 矩阵 / §2.8 / §6.1 / §6.4 同步；`check-docs` 绿

## 0.12.1 移动端 WebSocket

**功能**
- [x] `interface.zig`：`.websocket` 加入两端清单（27→28），移出 `must_not_have`、加入 `must_have`
- [x] 两端 `window.zilt.ws.connect / send / close` 可用（事件 `wsEvent {id, kind, data, binary, code, err}`；事件只回发起窗口，close/error 释放映射）
- [x] `wss` 证书 / 明文策略对齐 `http`：iOS 系统信任链 + ATS（`NSAllowsLocalNetworking`）、Android `NetworkSecurityPolicy` 预检（`CleartextNotAllowed`）；`insecure_tls` → `InsecureTlsUnsupported`
- [x] 关闭码 / 错误传播 / 连接清理：iOS 取消走 close 事件（didComplete 去重），Android onClosed/onFailure 事件 + 链接表释放

**验证**
- [x] 单测：`mobile_ws.zig` 新增 2 项（Links 映射 / 满表；事件载荷 open/message/binary/close/error JSON 映射）；`zig build test` 656 通过 + 1 既有 AppContainer(D: ACL) 失败
- [x] 模拟器 / emulator CI：`[ios] ws ok=true`（run 50815059499）、`[android] ws ok=true`（run 50815059688）；本地 `scripts/ws_echo.py` + 127.0.0.1（匹配 demo ACL），iOS 轮询等待服务就绪 / Android adb reverse 8765
- [x] 文档：平台计数 28、能力矩阵安全/数据 6/7、§2.8 / §6.1 / §6.4 / README 同步；`check-docs` 绿

## 0.12.2 移动端消息对话框

**功能**
- [x] 新增异步 `window.zilt.mobile.dialog.message / confirm / ask`（返回 Promise；不桥接同步 `dialog_fn`，避免主线程死锁）
- [x] iOS：`UIAlertController`（主线程）；Android：`AlertDialog`（主线程）；按钮 / 取消 / 默认值 / 输入校验
- [x] `interface.zig` 不登记 `.dialog`（保持桌面同步语义不撒谎）；`docs/ZILT.md` §2.8 写明异步面
- [x] 错误码：参数非法（`InvalidDialogArgs`）/ 无宿主（`NoDialogHost`）/ 单飞（`DialogInProgress`）/ 输入校验（`InputRequired` / `InputTooLong`）→ 明确错误，不挂起 Promise

**验证**
- [x] 单测：action 分派 / 参数校验 / 结果 JSON 形状（`src/zilt/mobile_dialog.zig` 新增 3 项 + `builtin.zig` 参数序列化 1 项；`zig build test --summary all`：661 通过 / 5 skip / 0 失败）
- [x] 模拟器 / emulator CI：message / confirm / ask 结果与取消路径（自动点按或原生回调路径）
  - 已接入：`ZILT_DIALOG_AUTO`（iOS）/ `ziltDialogAuto`（Android）按序自动响应；CI 断言 `dialog api=true`、`dialog ok=true`、`dialog presented kind=ask`、`dialog auto kind=ask token=ok:Zilt-Ask`、`dialog done kind=confirm ok=true confirmed=false cancelled=true`（iOS）/ `dialog done action=confirm confirmed=false cancelled=true`（Android）
  - Android run 50822157421 通过（`dialog ok=true`）；iOS 首轮 run 50822157159 因 runner 未分配到（cancelled）未执行，重跑暴露两处 iOS 探针问题：① 分享面板（`UIActivityViewController`）先于对话框打开 → `presentedViewController` 非空 → `DialogInProgress`；② `dismissViewController` 释放 `presentedViewController` 需下一次 runloop，连续对话框之间 0ms 间隔再次 `DialogInProgress`。已在 0.12.3 修复（iOS 探针 share 移至对话框断言之后；自动响应模式下连续对话框间隔 450ms）
  - iOS 复跑取证（run `51345814793`）：拿到了真实 `macos-15` runner 并跑完模拟器。`ios-run.log` 实测 message、confirm-ok、confirm-cancel、ask、ask 默认值各子项均成功；但第 3 个 ask（`a3` 取消路径）触发 `DialogInProgress`（`finishDialog` 先清 `pending_dialog` 再异步 `dismissViewController`，UIKit dismiss 收尾未释放 `presentedViewController`），导致汇总 `dialog ok=false`（证据 artifact ID `17669431830` 已存档）。修复：`presentDialog` 在 `pending_dialog == null` 时对残余 `presentedViewController` 做有界主线程 `NSRunLoop` 排空（30×0.05s，最多 1.5s，释放即退出，超时仍 fail-closed）。
  - **iOS 收口通过（run `51351150073`，head `0bd2091`）**：一次排到 runner 无重试，`completed/success`（16/16 步骤全过）；`Assert logs` 中 `grep -qF "[ios] dialog api=true"`、`grep -qF "[ios] dialog ok=true"`、`grep -qF "[ios] dialog presented kind=ask"`、`grep -qF "[ios] dialog auto kind=ask token=ok:Zilt-Ask"`、`grep -qF "[ios] dialog done kind=confirm ok=true confirmed=false cancelled=true"` 全部断言通过。0.12.2 移动端对话框模拟器证据闭环。
- [x] 文档：§6.4 / §2.8 同步（另含 §6.1 / §6.5 / 事件表 / README 边界）

## 0.12.3 原生插件窗口上下文

**功能**
- [x] iOS C ABI：新增 `zilt_native_plugin_register_ex`，回调携带 `zilt_native_invoke_ctx { window_id, is_main_thread, view_controller }`（调用方 `UIViewController`），按调用 webview 路由
- [x] Android JNI：`Bridge.NativePlugin.invokeWithContext(ctx, ...)` 携带 `NativePluginContext(windowId, activity, webView, mainThread)` 与窗口 id；Zig 调 `invokeNativePluginWithContext` 传入调用方 `window_id`，宿主按调用 webview 路由
- [x] 旧 ABI / 旧签名保留兼容 shim：iOS 旧 `zilt_native_plugin_register` / 旧 `InvokeFn` 内部适配；Android `invokeWithContext` 默认实现委托旧 `invoke`，旧 `invokeNativePlugin` 保留并回落当前 Activity/WebView；示例新增 `legacyNative` 走旧签名
- [x] `nativePlugins.invoke` 从发起窗口取得上下文，主线程派发（iOS WebKit 主线程回调并如实标记 `is_main_thread`；Android `Handler(mainLooper)`）；`nativePluginResult` 按 `requestId → window_id` 路由（`mobile_native.RequestWindows`）

**验证**
- [x] 单测：`mobile_native.zig` 2 项（路由表 add/覆盖/remove/reset + 空/超长/满表边界）；`platform/ios/native_plugins.zig` 3 项（`InvokeContext` C 布局、新 ABI 上下文、旧 ABI 兼容回归 + 错误路径）；`zig build test --summary all`：666 通过 / 5 skip / 1 既有 AppContainer(D: ACL) 失败
- [x] `zig build mobile-ios-lib`（3 ABI）、`zig build mobile-android-lib`（arm64-v8a + x86_64）编译通过
- [x] 模拟器 / emulator CI：断言 `[ios] nativeCtx ok=true legacyOk=true`、`[android] nativeCtx ok=true legacyOk=true`（上下文非空 / `windowId` 匹配 / UI 线程标记 / 旧签回显）
  - Android ✅：run `51083432727`（`03bd032`）通过，日志含 `[android] nativeCtx ok=true legacyOk=true ctx={"windowId":1,"hasActivity":true,"hasWebView":true,"mainThread":true,"platform":"android"}` 及 `nativeCtxOk:true, legacyOk:true`
  - iOS ✅：run `51345814793`（SHA `304eab2`）拿到真实 runner 在模拟器跑出 `[ios] nativeCtx ok=true legacyOk=true ctx={"hasViewController":true,"mainThread":true,"windowId":1,"platform":"ios"}` 与 `nativeOk=true nativeList=[demoNative,legacyNative]`，`Assert logs` 中对应 grep 已执行通过（该 run 整体 failure 仅因 0.12.2 dialog）；随后新 run `51351150073`（head `0bd2091`）**整体 `completed/success`** 并再次通过 `grep -qF "[ios] nativeCtx ok=true legacyOk=true"` 断言。
- [x] 文档：§2.8 / §6.4 / §6.9 / ROADMAP 同步；`check-docs` 绿

## 0.12.4 可复用库 I：Zig 包 + 插件 SDK

**功能**
- [x] 共享层抽为独立 Zig 包（`packages/` + `build.zig.zon` 含 `fingerprint`）：`http-shared`（`http_shared`/`net`）、`ws-std`（`ws_std`/`ws`，`.path` 依赖 http-shared）、`sqlite-ffi`（`sqlite_ffi`/`sql`）、`plugin-kit`（`plugin_kit` 插件协议与宿主代理/服务器框架）；框架 `src/zilt/*.zig` 保留薄转发层经包依赖复用，`src/tools/package_imports.zig` 统一接线桌面/iOS/Android/`mobile_build.zig`/模板 `zilt_mod`
- [x] 官方 TS 插件 SDK（`packages/plugin-sdk-ts/`，`@zilt/plugin-sdk` v0.1.0，零运行时依赖，Node ≥18.18）：类型化 `zilt/fs`/`zilt/http`/`zilt/settings` 反向 RPC 客户端（`HostClient`/`HostRpcError`）、`servePlugin`/`createPluginServer`（按行并发派发避免反向 RPC 自死锁）、`defineManifest`/`buildManifest`/`validateManifest`、`zilt-plugin.test.json` 运行器（`runPluginTests` + `createMockHost` + `zilt-plugin-test` CLI）与 `types/` 类型声明
- [x] Zig 插件 SDK（`packages/plugin-kit/`）：`protocol` MCP stdio 单行 JSON-RPC 编解码/分类 + `proxy` 反向 RPC 参数构造/结果解码 + `server` MCP stdio 服务器框架与宿主事件框架（`zilt/host-event` → `zilt/plugin-event`）
- [x] `zilt plugin new --ts|--zig` 模板（`src/tools/plugin_sdk_templates.zig`，`--ts` 7 文件 / `--zig` 6 文件，互斥校验，`--plugin-kit-path` 自动转相对插件根的正斜杠 `.path`；默认无参模板保留原 5 文件）
- [x] 工程集成：`zilt init` 复制 `packages/`（跳过 `.zig-cache`/`zig-out`）且模板 `build.zig.zon`/`build.zig` 预接线；`zilt upgrade` vendored 目录新增 `packages`（旧工程缺目录跳过备份；缺包接线时最小幂等补齐 `build.zig`/`build.zig.zon` 并先备份原文件）

**验证**
- [x] 独立示例工程仅依赖 Zig 包即可编译并通过单测（不依赖桌面壳）：`examples/standalone-packages` 只在 `build.zig.zon` `.path` 依赖四个包、`src/main.zig` 仅 import 四个包模块（不 import `zilt`），本地 `zig build` / `zig build run` / `zig build test` 通过（4/4 tests passed）
- [x] 包与框架测试：`zig build test-packages` 7 个包测试模块全过；根 `zig build test --summary all` 为 639 pass / 2 skip / 1 既有 AppContainer(D: ACL) 失败（包测试以独立 `b.addTest` 产物挂入 `test_step`，总覆盖未丢）
- [x] TS / Zig SDK 模板 mock-host 测试通过；`npm pack` 产物校验（`scripts/test-plugin-sdks.mjs` 本地全过）：
  - TS SDK `node --test` 7/7 通过；真实 `npm pack` 产出 tarball（11 文件白名单，排除 `test/`）→ 解包后动态 `import` `index.mjs`/`test-runner.mjs` 导出校验通过
  - `--ts` 工程经 `npm install --offline --omit=dev <tarball>` 安装真实打包产物后：`zilt plugin check` / `zilt plugin test` / 包内 `zilt-plugin-test`（2/2）/ `tsc --strict` 0 错 / mockHost 反向 `zilt/settings` RPC（get/set/all 4/4）/ `windowMoved` → `echoEvent` 宿主事件回环全部通过
  - `--zig` 工程：`zig build` / `zig build test` / `zilt plugin check` / `zilt plugin test` / 解包内 `zilt-plugin-test`（2/2）/ mockHost 反向 `zilt/settings` RPC（4/4）/ `echoEvent` 事件回环全部通过
  - 默认模板回归仍为原 5 文件且 `zilt plugin check` 通过；vendored `zilt init` vanilla 工程 `zig build` 通过；模拟缺 `packages/` 的 `0.0.1` 旧工程 `zilt upgrade` 后自动补齐接线并 `zig build` 通过；`zig build mobile-ios-lib` 通过
- [x] 模板一致性检查（`scripts/check-templates.mjs`）通过；文档 §4.7 / §4.11 / §7.2 / §7.4、README、ROADMAP、对比文档同步；CI 已接入 `ci.yml` Linux job（`Standalone packages & plugin SDK E2E (v0.12.4)`，`ZILT_REQUIRE_TSC=1`；CI run `51341479842` 已 success）
  - CI 回填（0.12.4 进行中补充）：首跑 `5785c1d` 的 Linux Unit tests 暴露 `sqlite_ffi` 独立测试缺 `link_libc = true`（Linux 严格检查，Windows 隐式链接未暴露）；修复提交 `5b12275` 后 CI run `51341479842` **整体 completed/success**（Linux GTK4 含 `Standalone packages & plugin SDK E2E (v0.12.4)` 步骤 success、Linux GTK3 legacy、Windows native、Windows ARM64 cross/native、Linux arm64 QEMU 均 success）；Android run `51336664460` success、macOS run `51336664486` success（0.12.4 桌面与 Android 远端全绿；iOS 原生上下文证据由后续 run `51345814793` 提供）。

## 0.12.5 可复用库 II：SQL 驱动抽象

**功能**
- [x] `sql.zig` 定义驱动接口（连接 / 参数绑定 / 事务 / 结果集）；SQLite 内置驱动
  - `sql.Engine`（`sqlite` / `mysql` / `postgresql`，`postgres` 别名、大小写不敏感，未知返回 `UnsupportedSqlEngine`）、`DriverVTable`（`close`/`query`/`execute`/`begin`/`commit`/`rollback`/`migrate`）与 `DriverSession`；SQLite 原有各端实现原封不动保留。
  - 纯函数参数绑定 `bindSqlLiterals`（方言 `.sqlite`/`.mysql`/`.postgresql`）：状态机跳过单引号、双引号、`--` 行注释与嵌套 `/* */` 块注释内的占位符；支持顺序 `?` 与 PG `$n`（可复用/乱序）；单引号双写转义、MySQL 反斜杠/`\0`/`\Z` 转义、PG 文本含 NUL 明确拒绝 `NulByteInTextParam`、非有限浮点拒绝 `InvalidFloatParam`、参数不足/多余分别报 `MissingBindParam`/`BindParamCountMismatch`。
- [x] `sql` 参数新增可选 `engine`（缺省 `sqlite`，向后兼容）
  - `system_api.SqlQuery`/`SqlMigrate` 增加 `engine: shared_sql.Engine = .sqlite`（既有结构体初始化全部向后兼容）；`builtin.zig` `Args` 增加可选 `engine` 并在 `__zilt.sql` 解析 `Engine.parse`。
  - JS 桥 `window.zilt.sql.query/execute/migrate` 支持可选第 4 参（字符串 `'mysql'`/`'postgresql'` 或 `{engine:...}`）；`engine` 为 `undefined` 时 `JSON.stringify` 省略该键，旧调用报文完全不变。非 SQLite 时 `db` 参数承载连接 DSN（`mysql://...`、`postgres://`/`postgresql://...` 或 libpq 风格 `host=... port=...` 键值，支持 IPv6 `[::1]:port` 与 percent 解码）。
- [x] 新增可复用 MySQL / PostgreSQL 驱动包（动态加载或纯协议；驱动缺失 / 连接失败 → 明确错误，不静默降级）
  - `packages/mysql-driver/`（`zilt_mysql_driver`，纯 Zig TCP Protocol::Text 无外部 C 库）：包分帧（3B LE + seq）、HandshakeV10 / HandshakeResponse41、AuthSwitchRequest、`mysql_native_password`（SHA1 挑战响应）与 `caching_sha2_password` 快速认证（`SHA256(pw) XOR SHA256(h2 ++ nonce)`）；`caching_sha2_password` 全量认证（`0x04`）在非 TLS 下明确返回 `UnsupportedAuthMethod` 绝不发明文；OK/ERR/EOF/ColumnDefinition41/lenenc 解码，INT 族→int、FLOAT/DOUBLE→real（含非有限值防御）→ 行集 JSON 对象数组与 `{"changes":N,"last_id":M}`；迁移事务 `BEGIN`→语句→`zilt_schema_migrations` upsert→`COMMIT`（失败 `ROLLBACK`）。
  - `packages/postgres-driver/`（`zilt_postgres_driver`，纯 Zig TCP Protocol 3.0 Simple Query）：StartupMessage、Cleartext（`R=3`）、MD5（`R=5`）、SCRAM-SHA-256（`R=10/11/12`，PBKDF2-HMAC-SHA256 + 服务端 nonce 扩展校验 + `m=` 强制扩展拒绝 + `v=` 服务端签名常量时间校验）；`Q` 查询的 RowDescription/DataRow/CommandComplete/ErrorResponse 解码（type OID int2/4/8/oid→int、bool→int 1/0、float4/8→real、numeric 等保留文本防精度丢失，`NULL`→null）；`$n` 与 `?` 字面量绑定、事务与迁移版本表（`ON CONFLICT DO UPDATE`）。明确边界：驱动 v1 为明文 TCP（PG 非 `disable` 的 `sslmode` 明确报 `UnsupportedTlsMode`，SSLRequest/TLS 留作后续增量）。
  - 五端 `runSqlOp` 在 `engine != .sqlite` 时统一转发到共享 `src/zilt/sql_drivers.zig`（每次操作独立会话、用完关闭），连接/认证/协议/SQL 错误一律原样上抛（如 `DriverConnectFailed`、`DriverAuthFailed`、`DriverQueryFailed`），绝不静默回退 SQLite；`.sqlite` 时各端原 SQLite 路径完全不变（Linux 不预加载 sqlite3、Android 不取 JNI）。
- [x] 桌面三端 + 移动两端共享同一契约；`interface.zig` / §2.4 / README 边界同步
  - `.sql` 能力枚举未新增（能力总数仍 77，平台清单仍 Win 63 / Linux 54 / macOS 41 / iOS 28 / Android 28）；`interface.zig` 契约不变，桌面/移动共享 `window.zilt.sql` 与 `sql` 包契约。`package_imports.addTo` 统一接线 9 个模块 import，`standaloneModules` 扩为 9 个独立测试模块；根与模板 `build.zig.zon` 含 6 个包依赖；`upgrade` `wireZonText` 改为按 6 个依赖 key 逐个补缺（支持从 0.12.4 部分升级且幂等、原文件先备份）。

**验证**
- [x] SQLite 全量单测 + 移动 CI 回归
  - 本地 `zig build` 通过；`zig build test-packages`（9 个模块测试产物）全绿；`zig build test` 641 pass / 2 skip / 仅 1 个既有 AppContainer D: ACL 失败（与 0.12.4 基线一致，无新增失败或 crash；工具链 83 pass）；`zig build mobile-ios-lib`（3 ABI）与 `zig build mobile-android-lib`（2 ABI）交叉编译全通过。远端回归回填：主 CI run `51345814716` **completed/success**、Android run `51345814877` **completed/success**（含模拟器回归）、macOS run `51345814881` **completed/success**；iOS 先由 run `51345814793` 实测 `[ios] sql ok=true`，再由新 run `51351150073`（head `0bd2091`）取得**整体 `completed/success`** 并通过 `Assert logs` 的 `grep -qF "[ios] sql ok=true"` 断言（同批 macOS run `51351149868` 亦 `completed/success`）。
- [x] MySQL / PostgreSQL 协议 / 连接失败路径单测；可选环境 e2e（不阻塞 CI）
  - `mysql-driver` 6/6 单测通过（DSN 5 类形态、认证 token 独立 Python hashlib 向量对齐、包帧/握手/OK/ERR/列定义/行类型映射、127.0.0.1:1 真实 `ConnectionRefused`→`DriverConnectFailed`、跨引擎 URL 拒绝）。
  - `postgres-driver` 7/7 单测通过（DSN 含引号键值与 `sslmode` 边界、MD5 与 SCRAM-SHA-256 独立 Python hashlib/hmac 向量对齐、服务端签名篡改/nonce 重放/`m=` 拒绝、消息帧/Startup/RowDescription/DataRow/ErrorResponse 解析、127.0.0.1:1 `DriverConnectFailed` 与 `UnsupportedTlsMode`）。排障中确认并规避了 Zig 0.17 切片界 `salt[8 .. 8 + usable]` 字面量 `8` 触发 `u4` 窄化加法的代码生成陷阱（改为显式 `usize` 端点）。`sql_drivers.zig` 2 项框架集成单测（`builtin` engine 解析 + 三类错误如实上抛）通过。
  - 环境边界：本机未运行真实 MySQL/PG 服务器，真实服务端 e2e 不作 CI 阻塞项（符合验收项「可选环境 e2e（不阻塞 CI）」约定）；协议编解码与认证密码学均以独立 Python `hashlib`/`hmac`/`pbkdf2` 向量与构造报文往返校验。
- [x] 文档同步；`check-docs` / `check-governance` 绿
  - `check-docs`、`check-governance`、`check-plugin-api`、`scripts/check-templates.mjs`、`scripts/check-runtime-js.mjs` 全部通过；`ZILT_REQUIRE_TSC=1 node scripts/test-plugin-sdks.mjs` 全部通过（`examples/standalone-packages` 已扩为 6 包消费、6/6 单测通过）；`zilt new` 新工程含 6 包依赖与源码 `zig build` 通过；模拟 0.12.4 工程（仅前 4 包依赖）经 `zilt upgrade` 自动补齐 mysql/pg 依赖（已存在 key 不重复）后 `zig build` 通过。文档 `ZILT.md` §2.4 / §4.11 / §6.4 / §7.4、`README.md`、`ROADMAP.md`、对比文档同步。

## 不在本清单（按约定忽略）

- 需 macOS / Linux / iOS **真机验证**的能力：macOS 更新器差分 / `auto_restart`、macOS/Linux 桌面文件关联、
  macOS / 移动端 WebView profile、跨平台二进制 IPC、各平台真机行为验收、远程推送真机验收
- 社区 / 多语言文档 / 公共插件市场运营
- 独立外部安全审计（排在 0.13.6，最后）
