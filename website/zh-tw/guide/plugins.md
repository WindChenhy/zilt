# 插件體系

Zilt 的插件平臺（v2）用於在不重新編譯宿主二進制的前提下擴展系統能力，並通過細粒度權限與進程隔離控制第三方代碼的風險。

## 1. 架構與執行模式

- **進程外插件監督**：外部插件作為獨立進程由宿主監督執行，崩潰時宿主不會被直接帶崩，可按策略重啟（`window.zilt.plugins.restart`）。
- **統一命令路由**：插件聲明的命令直接掛載到 `window.zilt.invoke('<plugin>.<cmd>', args)` 下，對前端調用方透明。
- **反向 RPC 與權限矩陣**：插件可以反向請求宿主能力（如彈出對話框、讀取受限目錄、發通知），每次調用都經過權限矩陣校驗，必要時向用戶彈出執行時授權請求。

## 2. 官方插件與精選集

倉庫的 `plugins/` 目錄維護了 **10 個官方插件**與官方精選索引（official index），覆蓋常見桌面集成場景（如文件系統擴展、系統信息、Shell 集成等）。多源 registry 支援對插件包來源與哈希進行校驗。

## 3. 前端管理插件

```js
// 查询全部进程外插件的运行监督状态
const status = await window.zilt.plugins.status();

// 调用插件暴露的命令（<插件名>.<命令名>）
const result = await window.zilt.invoke('my-plugin.doSomething', { input: 'abc' });

// 读取插件声明的设置 schema 与当前值，修改某项设置
const settings = await window.zilt.plugins.settings('my-plugin');
await window.zilt.plugins.setSetting('my-plugin', 'autoStart', true);
```

## 4. 開發自己的插件

插件 API（manifest v2 字段定義、反向 RPC 協議、權限聲明格式、打包與簽名校驗）以代碼生成文檔為準，保證與源碼零漂移：

- **[插件 API 完整參考 PLUGIN_API.md](https://github.com/WindChenhy/zilt/blob/main/docs/PLUGIN_API.md)**（由 `zig build gen-plugin-api` 生成，CI 強制校驗一致性）
- 倉庫內 `plugins/` 目錄下的官方插件源碼是最直接的參考實現。
- 安全與權限模型也請參考 [安全模型與權限 ACL](/zh-tw/guide/security-acl)。

::: tip 貢獻插件到官方索引
如果你寫了一個通用且質量穩定的插件，歡迎先在 [Discussions Show and tell](https://github.com/WindChenhy/zilt/discussions/categories/show-and-tell) 分享，再通過 Issue 提案納入精選索引。
:::
