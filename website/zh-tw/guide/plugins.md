# 插件體系

Zilt 的插件平臺（v2）允許在不重新編譯宿主應用的前提下擴展能力，並通過**進程隔離 + 權限矩陣 + 用戶執行時授權**三層機制約束第三方代碼。

## 1. 插件是怎麼跑的

- **進程外獨立進程**：每個外部插件由宿主拉起為獨立子進程並監督執行（supervised）。插件崩潰不會直接拖垮主程序，宿主可按策略重啟。
- **統一命令路由**：插件在 manifest 裡聲明的命令，前端直接用普通 `invoke` 調用，名字格式為 `'<插件名>.<命令名>'`。
- **反向 RPC 調宿主能力**：插件想讀寫文件、發 HTTP 請求、發系統菜單項時，不是任意裸調，而是通過宿主代理接口請求——宿主檢查插件聲明的 `permissions` 和用戶授權後再代為執行。
- **事件訂閱與設置貢獻**：插件可訂閱應用事件（如 `windowMoved`）、向外發事件、聲明自己的設置 schema（宿主設置界面可直接渲染表單）。

## 2. 在宿主裡掛載插件：`Config.plugins` 與權限策略

插件根目錄包含 `zilt-plugin.json` 與編譯好的可執行入口（`entry` 指定）。在 `src/main.zig` 的 `zilt.Config` 中聲明來源：

```zig
.plugins = &.{
    .{ .path = "plugins/demo" },        // 本地路径（相对或绝对路径）
    // git 来源形如 "git:owner/repo"：先经包管理工具落地为磁盘路径后再写入 path
},
```

同時建議按安全級別搭配 `Config` 上的兩個字段（完整解釋見 [安全模型與 ACL](/zh-tw/guide/security-acl)）：

- `.plugin_sandbox = .auto`（預設）/ `.strict`：`.strict` 下平臺沙箱能力不足會直接拒絕裝載，適合只跑可信沙箱插件的場景。
- `.plugin_permissions = .prompt`：第三方插件建議從預設的 `.allow` 改為 `.prompt`，敏感資源調用前彈窗徵得用戶同意；環境變量 `ZILT_PLUGIN_PERMISSIONS`（`allow`/`prompt`/`deny`）可在 CI 中覆蓋。

### 用倉庫自帶的 `demo` 插件練手

框架倉庫的 `plugins/demo/zilt-plugin.json` 就是一個完整的真實示例（它的 `name` 是 `"demo"`，聲明的命令有 `echo`、`fail`、`emit`、`hostFs`、`hostHttp` 等）：

```js
// 查看宿主当前监督的插件状态
const st = await window.zilt.plugins.status();

// 调用插件命令：<插件名>.<命令名>（demo 插件的 echo）
const echoResult = await window.zilt.invoke('demo.echo', { text: 'hello plugin' });
console.log(echoResult);
```

## 3. 一個插件 manifest 長什麼樣（`zilt-plugin.json`）

以下字段直接摘自倉庫 `plugins/demo/zilt-plugin.json`（真實官方示例，去掉了部分長字段）：

```json
{
  "name": "demo",
  "version": "1.0.0",
  "description": "示例插件",
  "platforms": ["windows", "linux", "macos"],
  "entry": {
    "windows": "bin/demo-plugin.exe",
    "linux": "bin/demo-plugin",
    "macos": "bin/demo-plugin"
  },
  "provides": {
    "commands": [
      { "name": "echo", "input": { "type": "object" }, "output": { "type": "object" } }
    ],
    "events": [
      { "name": "demoEvent", "payload": { "type": "object" } }
    ]
  },
  "subscribes": ["windowMoved"],
  "permissions": {
    "fs": ["appData/**"],
    "http": ["http://127.0.0.1:8788/**"]
  },
  "contributes": {
    "settings": {
      "type": "object",
      "properties": {
        "greeting": { "type": "string", "default": "hello" },
        "count": { "type": "integer", "default": 3 },
        "enabled": { "type": "boolean", "default": true }
      }
    }
  }
}
```

要點：
- `entry` 按平臺給出相對插件根目錄的可執行文件路徑（跨平臺插件分別編譯 Win/Linux/macOS 二進制）。
- `provides.commands` 用 JSON Schema 描述入參 `input` 和出參 `output`；前端調用名是 `<name>.<command>`（如 `demo.echo`）。
- `permissions` 是插件**申請**的資源範圍（`fs`、`http` 等），最終能不能用還受宿主 `plugin_permissions` 策略與用戶執行時授權控制（**deny 優先**）。
- `contributes.settings` 用 JSON Schema 聲明插件設置項（支援 `string / integer / boolean / array`、預設值、`enum`、`nullable` 等）。

## 4. 前端管理插件的完整 API（`window.zilt.plugins`）

```js
// 1) 运行监督状态
const status = await window.zilt.plugins.status();

// 2) 手动重启某个出问题的插件
await window.zilt.plugins.restart('demo');

// 3) 读取插件设置 schema + 当前值，并修改设置项
const settings = await window.zilt.plugins.settings('demo');
await window.zilt.plugins.setSetting('demo', 'count', 5);

// 4) 运行时权限管理（用户授权保存在 <appData>/plugin-acl.json）
const perms = await window.zilt.plugins.permissions.list();

// 响应一次权限申请弹窗（allow 布尔值；opts.remember=true 记住选择）
await window.zilt.plugins.permissions.respond(requestId, true, { remember: true });

// 代码直接授予或撤销（kind 如 'fs' / 'http'，pattern 如 'appData/**'）
await window.zilt.plugins.permissions.grant('demo', 'fs', 'appData/**');
await window.zilt.plugins.permissions.revoke('demo', 'fs', 'appData/**');
```

## 5. 官方插件與開發資料

- 框架倉庫內置 **30 個官方插件**（10 個 Node `.mjs` 插件 + 20 個純 Zig 原生二進位插件，後者不依賴 Node）與官方精選 registry 索引（多源索引支援校驗包哈希和來源，附五端平台支援矩陣）；完整清單與呼叫範例見 [官方外掛目錄](/zh-tw/guide/official-plugins)。
- **插件 API 完整參考**：[`docs/PLUGIN_API.md`](https://github.com/WindChenhy/zilt/blob/main/docs/PLUGIN_API.md) —— 由 `zig build gen-plugin-api` 從源碼生成，CI 強制校驗與代碼零漂移（含 manifest v2 全部字段、反向 RPC 消息格式與權限矩陣說明）。
- 最直觀的學習材料是倉庫 `plugins/` 下官方插件的源碼，以及 `plugins/demo` 裡的迴環冒煙用例（覆蓋 echo/fail/emit/宿主文件代理/宿主 HTTP 代理/菜單/設置）。

::: tip 想分享你寫的插件？
先在 [Discussions Show and tell](https://github.com/WindChenhy/zilt/discussions/categories/show-and-tell) 發帖介紹（附 GitHub 倉庫和使用示例），社區用過覺得穩定後，可提 Issue 申請收錄進官方精選索引。
:::
