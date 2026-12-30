# 移动端开发、MCP / AI Agent 与调试工具

这一篇讲三块 Zilt 特色能力：**iOS / Android 工程与原生桥接 API**、**MCP 与 AI Agent 直接驱动应用**、以及日常自动化调试工具。

## 1. 移动端开发（iOS / Android）

### 1.1 工具链要求与能力边界

- **Android**：需要 Android SDK + **NDK r27** + **JDK 17**（来自 `zilt mobile doctor` 检查规则）。
- **iOS**：需要 **macOS + 完整 Xcode**（`zig build mobile-ios-lib` 可在任意平台做静态库交叉编译检查，但生成签名运行包必须在 Mac 上）。
- **存储分区差异**：iOS 支持按窗口 `partition`（`data_partition`）与 `incognito` 无痕数据存储；**Android WebView 不支持每窗口独立数据目录**（Android 能力数 28，iOS 30，两端对等交集 28 项）。
- **诚实边界**：iOS / Android 当前有编译检查与模拟器/emulator CI 证据，但**真机验证整体暂缓**（作者暂无测试真机），上架前请务必在真机上自测。

### 1.2 `zilt mobile` 命令全流程（参数取自 CLI 内置帮助）

```sh
# 1) 在已有桌面项目根目录生成原生壳工程
zilt mobile init --platform android -d . -n "My App"
zilt mobile init --platform ios -d . -n "My App"
# init 产物：
#   iOS     → ios/ 壳工程（Info.plist / main.m / build.sh / project.yml）
#   Android → android/ Gradle 工程（MainActivity / Bridge / WebViewAssetLoader）
# 这两个目录属于生成物，.gitignore 默认已忽略，团队成员各自用 init 重建

# 2) 环境自检
zilt mobile doctor --platform android
zilt mobile doctor --platform ios

# 3) 构建
zilt mobile build --platform android            # debug = assembleDebug
zilt mobile build --platform android --release  # release = bundleRelease（产出 AAB！不是 APK）
zilt mobile build --platform android --arch arm64
# iOS：debug 走 ios/build.sh 的 simulator 模式；加 --release 走 device 真机模式

# 4) 构建 → 安装 → 启动 → 日志流 一条龙（支持热重载 dev-url 注入壳工程）
zilt mobile run --platform android
zilt mobile run --platform android --device <设备id>
zilt mobile run --platform android --dev-url http://10.0.2.2:5173  # 模拟器访问宿主 Vite dev server
zilt mobile run --platform android --no-build   # 跳过构建直接安装启动
zilt mobile run --platform android --dry-run    # 只打印将执行的命令不真正运行（排查配置神器）
```

所有 `--platform` 都可简写为 `-p`（`init` 还接受 `-d` 目录与 `-n` 应用名、覆盖已有目录加 `--force`）。

### 1.3 移动端前端 API（`window.zilt.mobile.*`）

移动端的原生操作大多是**异步回调型**（系统弹窗/权限框需要用户交互），所以 Zilt 统一把它们封装成 **Promise**，底层通过带 `requestId` 匹配的事件回传结果——你直接 `await` 即可。

| API | 返回值 / 行为说明 |
|---|---|
| `mobile.share(opts)` | 调起系统分享面板（`opts` 如 `{ title, text, url }` 按原生桥参数传递） |
| `mobile.haptic(style)` | 震动反馈，`style` 默认 `'medium'`（如 `'light' / 'medium' / 'heavy'`） |
| `mobile.pick({ kind, multiple, mimeTypes })` | 系统文档/照片选择器。`kind: 'document' \| 'image'`（默认 document）；`multiple` 仅 document 保证多选。返回 `{ ok, cancelled, files: [{ name, mime, size, path }], error? }` |
| `mobile.save({ path, suggestedName, mimeType })` | 系统「另存为」。`path` 必须是**应用沙盒内已存在文件**的路径；返回 `{ ok, cancelled, path, error? }`（`path` 为用户落盘位置） |
| `mobile.pickFolder()` | 系统文件夹选择，返回 `{ ok, cancelled, path, uri, error? }` |
| `mobile.location(opts)` | 获取定位（`mobileLocation` 事件回传）。成功 `{ ok: true, latitude, longitude, accuracy, altitude?, heading?, speed?, timestamp?, requestId }`，失败 `{ ok: false, requestId, error }` |
| `mobile.biometric.available()` | 返回 Promise（走原生桥），查是否支持生物识别及设备密码回退 |
| `mobile.biometric.authenticate(reason, { allowDeviceCredential })` | 弹生物识别验证；`allowDeviceCredential: true` 允许回退到设备密码/图案。返回 `{ ok: true, requestId }` 或 `{ ok: false, requestId, error, code }` |
| `mobile.dialog.message(text, { title, okText })` | 原生消息弹窗，返回 `{ ok, action, confirmed, cancelled, value, error }` 结构 |
| `mobile.dialog.confirm(text, { title, okText, cancelText, destructive })` | 原生确认框（`destructive: true` 显示破坏性红色样式） |
| `mobile.dialog.ask(text, { title, defaultValue, placeholder, required, maxLength, trim })` | 原生文本输入弹窗，用户输入文本在结果 `value` 字段 |

完整示例——拍照/选图并保存到相册/文件：

```js
// 选一张图片
const picked = await window.zilt.mobile.pick({ kind: 'image', multiple: false });
if (!picked.ok || picked.cancelled || picked.files.length === 0) {
  console.log('用户取消或选择失败', picked);
} else {
  const file = picked.files[0];
  console.log('选中文件：', file.name, file.mime, file.size, file.path);
  // 如需导出到系统位置，再用 mobile.save({ path: file.path, suggestedName: file.name, mimeType: file.mime })
}
```

### 1.4 条码/二维码、NFC、推送与原生插件

```js
// 1) 摄像头扫码（两端统一模态扫码页 → 返回 Promise）
const scan = await window.zilt.barcode.scan({ formats: ['qr', 'ean13'] }); // formats 为空数组表示默认支持格式
if (scan.ok) console.log('扫码结果：', scan.value, scan.format);

// 2) NFC NDEF 读写（需要硬件；模拟器或无 NFC 设备返回 NfcUnavailable）
const nfc = await window.zilt.nfc.read(); // 成功 { ok: true, records: [{ tnf, type, id, payload }], requestId }
await window.zilt.nfc.write({ records: [{ tnf: 1, type: 'T', id: '', payload: '...' }] });

// 3) 远程推送注册（APNs / FCM）
const reg = await window.zilt.push.register({ foreground: 'banner' }); // foreground: 'banner' | 'none'
// 后续的 token 刷新与收到的推送消息统一走 'pushNotification' 事件：
const offPush = window.zilt.on('pushNotification', (p) => {
  // p.kind: 'registration'（注册回执） | 'token'（token 刷新） | 'message'（收到推送）
  if (p.kind === 'message') console.log('收到推送：', p);
});

// 4) 原生插件调用（iOS/Android 原生侧注册的插件表）
const plugins = await window.zilt.nativePlugins.list();
const res = await window.zilt.nativePlugins.invoke('pluginName', 'commandName', { foo: 1 });
```

**桌面端调用边界**：`window.zilt.mobile.*` 在桌面端调用返回 `MobileNotAvailable`；`barcode` / `nfc` 等在无对应硬件的环境同样如实报错，不会伪造成功。

## 2. MCP 与 AI Agent 直接驱动你的应用

这是 Zilt 的一个大差异化点：**你不需要额外写一层 MCP Server，你在 `src/commands.zig` 里写的每个命令会自动变成 MCP 工具（tool）**。

### 2.1 原理（来自 `src/zilt/mcp.zig`）

- MCP 的 `tools/list` 直接从编译期的 `Commands` 元数据展开：tool 名字就是你的 Zig 函数名（如 `greet`、`readNote`），`inputSchema` 由 Zig 参数结构体自动转换成 JSON Schema，`description` 为 `"Zilt 命令 <名字>"`。
- `tools/call` 收到请求后，经过 **`tools_allowlist`（工具白名单）检查**，直接走和前端 `window.zilt.invoke` 同一个 `ipc.dispatch(Commands, ...)` 命令分发器执行。也就是说**权限和行为与前端调命令一致**。
- 白名单之外的工具调用返回 `ToolNotAllowed: <名字>`。

### 2.2 用 `zilt mcp` 以 stdio 启动

`zilt mcp [app]` 的实现方式很干净：它以 stdio 模式原地 spawn 你的应用二进制，注入环境变量 `ZILT_HEADLESS=1 ZILT_MCP_STDIO=1`（headless 无窗口 + MCP stdio 通信），stdin/stdout/stderr 直接继承——**不额外开任何本地 TCP 端口，也不经过中间桥接进程**。

```sh
# 指定应用 exe 路径作为参数
zilt mcp ./zig-out/bin/my-app.exe

# 或用环境变量 ZILT_MCP_APP 指定默认应用路径（省略参数时默认取同目录 zilt-app）
ZILT_MCP_APP=/path/to/my-app zilt mcp

# Agent 专用子模式
zilt mcp agent
```

### 2.3 接入 Claude Desktop / Cursor 等 MCP 客户端

在 MCP 客户端的配置文件（例如 Claude Desktop 的 `claude_desktop_config.json`）中添加：

```json
{
  "mcpServers": {
    "my-zilt-app": {
      "command": "/path/to/zilt",
      "args": ["mcp", "/path/to/your/zig-out/bin/zilt-app"],
      "env": {
        "ZILT_MCP_APP": "/path/to/your/zig-out/bin/zilt-app"
      }
    }
  }
}
```

重启 MCP 客户端后，AI 模型就能列出并调用你在 `src/commands.zig` 中定义的全部工具。例如你的命令写了 `searchFiles({ query })`、`createDocument({ title, body })`，AI 就能直接调用它们完成用户的自然语言任务。

::: tip 面向 Agent 设计命令的建议
因为 AI 看到的是 Zig 参数类型生成的 JSON Schema，给参数起清晰的名字、保持结构扁平、在命令出错时返回明确的错误名或 `{ ok, reason }`，都能显著提高 Agent 调用的成功率。
:::

## 3. 日常调试与自动化工具

### `zilt shot`：命令行一键拉起应用截图

不需要手写自动化脚本，CLI 自带启动应用、等待渲染、截图保存 PNG 的工具：

```sh
# Windows 实装程度最高（平台支持以当前版本 CLI 帮助为准）
zilt shot ./zig-out/bin/zilt-app.exe -o shot.png --settle 800 --timeout 10000
```

参数含义：`--settle <ms>` 启动后等待多少毫秒再截（给页面动画/数据加载留时间），`--timeout <ms>` 整个操作最长等待时间。适合写 CI 冒烟验证「应用能起来且首屏渲染正常」。

### 页内 DevTools 与日志

- **打开浏览器开发者工具**：`await window.zilt.webview.devtools()`（Windows 打开 WebView2 DevTools，macOS 需 WebKit 开启开发菜单支持，Linux WebKitGTK 打开 Inspector）；Linux 还支持 `closeDevtools()` 与 `getDevtoolsState()`（Windows `closeDevtools` 返回不支持错误）。
- **运行期执行脚本**：`const r = await window.zilt.eval('1 + 2')` 在当前 WebView 执行任意 JS 并返回结果（Promise）。
- **日志上报**：前端 `window.zilt.log('info', '用户点击了导出')` 把日志写进框架日志；Zig 后端用 `zilt.log.print("[tag] {s}", .{msg})` 输出。排障时配合 `zilt doctor --json` 先排除环境缺依赖，再去 [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) 提问，效率最高。
