# 插件体系

Zilt 的插件平台（v2）用于在不重新编译宿主二进制的前提下扩展系统能力，并通过细粒度权限与进程隔离控制第三方代码的风险。

## 1. 架构与运行模式

- **进程外插件监督**：外部插件作为独立进程由宿主监督运行，崩溃时宿主不会被直接带崩，可按策略重启（`window.zilt.plugins.restart`）。
- **统一命令路由**：插件声明的命令直接挂载到 `window.zilt.invoke('<plugin>.<cmd>', args)` 下，对前端调用方透明。
- **反向 RPC 与权限矩阵**：插件可以反向请求宿主能力（如弹出对话框、读取受限目录、发通知），每次调用都经过权限矩阵校验，必要时向用户弹出运行时授权请求。

## 2. 官方插件与精选集

仓库的 `plugins/` 目录维护了 **10 个官方插件**与官方精选索引（official index），覆盖常见桌面集成场景（如文件系统扩展、系统信息、Shell 集成等）。多源 registry 支持对插件包来源与哈希进行校验。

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

## 4. 开发自己的插件

插件 API（manifest v2 字段定义、反向 RPC 协议、权限声明格式、打包与签名校验）以代码生成文档为准，保证与源码零漂移：

- **[插件 API 完整参考 PLUGIN_API.md](https://github.com/WindChenhy/zilt/blob/main/docs/PLUGIN_API.md)**（由 `zig build gen-plugin-api` 生成，CI 强制校验一致性）
- 仓库内 `plugins/` 目录下的官方插件源码是最直接的参考实现。
- 安全与权限模型也请参考 [安全模型与权限 ACL](/guide/security-acl)。

::: tip 贡献插件到官方索引
如果你写了一个通用且质量稳定的插件，欢迎先在 [Discussions Show and tell](https://github.com/WindChenhy/zilt/discussions/categories/show-and-tell) 分享，再通过 Issue 提案纳入精选索引。
:::
