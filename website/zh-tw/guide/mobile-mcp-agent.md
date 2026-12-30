# 移動端開發、MCP / AI Agent 與偵錯工具

這一篇講三塊 Zilt 特色能力：**iOS / Android 工程與原生橋接 API**、**MCP 與 AI Agent 直接驅動應用**、以及日常自動化偵錯工具。

## 1. 移動端開發（iOS / Android）

### 1.1 工具鏈要求與能力邊界

- **Android**：需要 Android SDK + **NDK r27** + **JDK 17**（來自 `zilt mobile doctor` 檢查規則）。
- **iOS**：需要 **macOS + 完整 Xcode**（`zig build mobile-ios-lib` 可在任意平臺做靜態庫交叉編譯檢查，但生成簽名執行包必須在 Mac 上）。
- **存儲分區差異**：iOS 支援按窗口 `partition`（`data_partition`）與 `incognito` 無痕數據存儲；**Android WebView 不支援每窗口獨立數據目錄**（Android 能力數 28，iOS 30，兩端對等交集 28 項）。
- **誠實邊界**：iOS / Android 當前有編譯檢查與模擬器/emulator CI 證據，但**真機驗證整體暫緩**（作者暫無測試真機），上架前請務必在真機上自測。

### 1.2 `zilt mobile` 命令全流程（參數取自 CLI 內置幫助）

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

所有 `--platform` 都可簡寫為 `-p`（`init` 還接受 `-d` 目錄與 `-n` 應用名、覆蓋已有目錄加 `--force`）。

### 1.3 移動端前端 API（`window.zilt.mobile.*`）

移動端的原生操作大多是**異步回調型**（系統彈窗/權限框需要用戶交互），所以 Zilt 統一把它們封裝成 **Promise**，底層通過帶 `requestId` 匹配的事件回傳結果——你直接 `await` 即可。

| API | 返回值 / 行為說明 |
|---|---|
| `mobile.share(opts)` | 調起系統分享面板（`opts` 如 `{ title, text, url }` 按原生橋參數傳遞） |
| `mobile.haptic(style)` | 震動反饋，`style` 預設 `'medium'`（如 `'light' / 'medium' / 'heavy'`） |
| `mobile.pick({ kind, multiple, mimeTypes })` | 系統文檔/照片選擇器。`kind: 'document' \| 'image'`（預設 document）；`multiple` 僅 document 保證多選。返回 `{ ok, cancelled, files: [{ name, mime, size, path }], error? }` |
| `mobile.save({ path, suggestedName, mimeType })` | 系統「另存為」。`path` 必須是**應用沙盒內已存在文件**的路徑；返回 `{ ok, cancelled, path, error? }`（`path` 為用戶落盤位置） |
| `mobile.pickFolder()` | 系統文件夾選擇，返回 `{ ok, cancelled, path, uri, error? }` |
| `mobile.location(opts)` | 獲取定位（`mobileLocation` 事件回傳）。成功 `{ ok: true, latitude, longitude, accuracy, altitude?, heading?, speed?, timestamp?, requestId }`，失敗 `{ ok: false, requestId, error }` |
| `mobile.biometric.available()` | 返回 Promise（走原生橋），查是否支援生物識別及設備密碼回退 |
| `mobile.biometric.authenticate(reason, { allowDeviceCredential })` | 彈生物識別驗證；`allowDeviceCredential: true` 允許回退到設備密碼/圖案。返回 `{ ok: true, requestId }` 或 `{ ok: false, requestId, error, code }` |
| `mobile.dialog.message(text, { title, okText })` | 原生消息彈窗，返回 `{ ok, action, confirmed, cancelled, value, error }` 結構 |
| `mobile.dialog.confirm(text, { title, okText, cancelText, destructive })` | 原生確認框（`destructive: true` 顯示破壞性紅色樣式） |
| `mobile.dialog.ask(text, { title, defaultValue, placeholder, required, maxLength, trim })` | 原生文本輸入彈窗，用戶輸入文本在結果 `value` 字段 |

完整示例——拍照/選圖並保存到相冊/文件：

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

### 1.4 條碼/二維碼、NFC、推送與原生插件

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

**桌面端調用邊界**：`window.zilt.mobile.*` 在桌面端調用返回 `MobileNotAvailable`；`barcode` / `nfc` 等在無對應硬件的環境同樣如實報錯，不會偽造成功。

## 2. MCP 與 AI Agent 直接驅動你的應用

這是 Zilt 的一個大差異化點：**你不需要額外寫一層 MCP Server，你在 `src/commands.zig` 裡寫的每個命令會自動變成 MCP 工具（tool）**。

### 2.1 原理（來自 `src/zilt/mcp.zig`）

- MCP 的 `tools/list` 直接從編譯期的 `Commands` 元數據展開：tool 名字就是你的 Zig 函數名（如 `greet`、`readNote`），`inputSchema` 由 Zig 參數結構體自動轉換成 JSON Schema，`description` 為 `"Zilt 命令 <名字>"`。
- `tools/call` 收到請求後，經過 **`tools_allowlist`（工具白名單）檢查**，直接走和前端 `window.zilt.invoke` 同一個 `ipc.dispatch(Commands, ...)` 命令分發器執行。也就是說**權限和行為與前端調命令一致**。
- 白名單之外的工具調用返回 `ToolNotAllowed: <名字>`。

### 2.2 用 `zilt mcp` 以 stdio 啟動

`zilt mcp [app]` 的實現方式很乾淨：它以 stdio 模式原地 spawn 你的應用二進制，注入環境變量 `ZILT_HEADLESS=1 ZILT_MCP_STDIO=1`（headless 無窗口 + MCP stdio 通信），stdin/stdout/stderr 直接繼承——**不額外開任何本地 TCP 端口，也不經過中間橋接進程**。

```sh
# 指定应用 exe 路径作为参数
zilt mcp ./zig-out/bin/my-app.exe

# 或用环境变量 ZILT_MCP_APP 指定默认应用路径（省略参数时默认取同目录 zilt-app）
ZILT_MCP_APP=/path/to/my-app zilt mcp

# Agent 专用子模式
zilt mcp agent
```

### 2.3 接入 Claude Desktop / Cursor 等 MCP 客戶端

在 MCP 客戶端的配置文件（例如 Claude Desktop 的 `claude_desktop_config.json`）中添加：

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

重啟 MCP 客戶端後，AI 模型就能列出並調用你在 `src/commands.zig` 中定義的全部工具。例如你的命令寫了 `searchFiles({ query })`、`createDocument({ title, body })`，AI 就能直接調用它們完成用戶的自然語言任務。

::: tip 面向 Agent 設計命令的建議
因為 AI 看到的是 Zig 參數類型生成的 JSON Schema，給參數起清晰的名字、保持結構扁平、在命令出錯時返回明確的錯誤名或 `{ ok, reason }`，都能顯著提高 Agent 調用的成功率。
:::

## 3. 日常偵錯與自動化工具

### `zilt shot`：命令行一鍵拉起應用截圖

不需要手寫自動化腳本，CLI 自帶啟動應用、等待渲染、截圖保存 PNG 的工具：

```sh
# Windows 实装程度最高（平台支持以当前版本 CLI 帮助为准）
zilt shot ./zig-out/bin/zilt-app.exe -o shot.png --settle 800 --timeout 10000
```

參數含義：`--settle <ms>` 啟動後等待多少毫秒再截（給頁面動畫/數據加載留時間），`--timeout <ms>` 整個操作最長等待時間。適合寫 CI 冒煙驗證「應用能起來且首屏渲染正常」。

### 頁內 DevTools 與日誌

- **打開瀏覽器開發者工具**：`await window.zilt.webview.devtools()`（Windows 打開 WebView2 DevTools，macOS 需 WebKit 開啟開發菜單支援，Linux WebKitGTK 打開 Inspector）；Linux 還支援 `closeDevtools()` 與 `getDevtoolsState()`（Windows `closeDevtools` 返回不支援錯誤）。
- **執行期執行腳本**：`const r = await window.zilt.eval('1 + 2')` 在當前 WebView 執行任意 JS 並返回結果（Promise）。
- **日誌上報**：前端 `window.zilt.log('info', '用户点击了导出')` 把日誌寫進框架日誌；Zig 後端用 `zilt.log.print("[tag] {s}", .{msg})` 輸出。排障時配合 `zilt doctor --json` 先排除環境缺依賴，再去 [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) 提問，效率最高。
