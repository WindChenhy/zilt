# 插件体系

Zilt 的插件平台（v2）允许在不重新编译宿主应用的前提下扩展能力，并通过**进程隔离 + 权限矩阵 + 用户运行时授权**三层机制约束第三方代码。

## 1. 插件是怎么跑的

- **进程外独立进程**：每个外部插件由宿主拉起为独立子进程并监督运行（supervised）。插件崩溃不会直接拖垮主程序，宿主可按策略重启。
- **统一命令路由**：插件在 manifest 里声明的命令，前端直接用普通 `invoke` 调用，名字格式为 `'<插件名>.<命令名>'`。
- **反向 RPC 调宿主能力**：插件想读写文件、发 HTTP 请求、发系统菜单项时，不是任意裸调，而是通过宿主代理接口请求——宿主检查插件声明的 `permissions` 和用户授权后再代为执行。
- **事件订阅与设置贡献**：插件可订阅应用事件（如 `windowMoved`）、向外发事件、声明自己的设置 schema（宿主设置界面可直接渲染表单）。

## 2. 在宿主里挂载插件：`Config.plugins` 与权限策略

插件根目录包含 `zilt-plugin.json` 与编译好的可执行入口（`entry` 指定）。在 `src/main.zig` 的 `zilt.Config` 中声明来源：

```zig
.plugins = &.{
    .{ .path = "plugins/demo" },        // 本地路径（相对或绝对路径）
    // git 来源形如 "git:owner/repo"：先经包管理工具落地为磁盘路径后再写入 path
},
```

同时建议按安全级别搭配 `Config` 上的两个字段（完整解释见 [安全模型与 ACL](/guide/security-acl)）：

- `.plugin_sandbox = .auto`（默认）/ `.strict`：`.strict` 下平台沙箱能力不足会直接拒绝装载，适合只跑可信沙箱插件的场景。
- `.plugin_permissions = .prompt`：第三方插件建议从默认的 `.allow` 改为 `.prompt`，敏感资源调用前弹窗征得用户同意；环境变量 `ZILT_PLUGIN_PERMISSIONS`（`allow`/`prompt`/`deny`）可在 CI 中覆盖。

### 用仓库自带的 `demo` 插件练手

框架仓库的 `plugins/demo/zilt-plugin.json` 就是一个完整的真实示例（它的 `name` 是 `"demo"`，声明的命令有 `echo`、`fail`、`emit`、`hostFs`、`hostHttp` 等）：

```js
// 查看宿主当前监督的插件状态
const st = await window.zilt.plugins.status();

// 调用插件命令：<插件名>.<命令名>（demo 插件的 echo）
const echoResult = await window.zilt.invoke('demo.echo', { text: 'hello plugin' });
console.log(echoResult);
```

## 3. 一个插件 manifest 长什么样（`zilt-plugin.json`）

以下字段直接摘自仓库 `plugins/demo/zilt-plugin.json`（真实官方示例，去掉了部分长字段）：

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

要点：
- `entry` 按平台给出相对插件根目录的可执行文件路径（跨平台插件分别编译 Win/Linux/macOS 二进制）。
- `provides.commands` 用 JSON Schema 描述入参 `input` 和出参 `output`；前端调用名是 `<name>.<command>`（如 `demo.echo`）。
- `permissions` 是插件**申请**的资源范围（`fs`、`http` 等），最终能不能用还受宿主 `plugin_permissions` 策略与用户运行时授权控制（**deny 优先**）。
- `contributes.settings` 用 JSON Schema 声明插件设置项（支持 `string / integer / boolean / array`、默认值、`enum`、`nullable` 等）。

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

## 5. 官方插件与开发资料

- 框架仓库内置 **10 个官方插件**与官方精选 registry 索引（多源索引支持校验包哈希和来源）。
- **插件 API 完整参考**：[`docs/PLUGIN_API.md`](https://github.com/WindChenhy/zilt/blob/main/docs/PLUGIN_API.md) —— 由 `zig build gen-plugin-api` 从源码生成，CI 强制校验与代码零漂移（含 manifest v2 全部字段、反向 RPC 消息格式与权限矩阵说明）。
- 最直观的学习材料是仓库 `plugins/` 下官方插件的源码，以及 `plugins/demo` 里的回环冒烟用例（覆盖 echo/fail/emit/宿主文件代理/宿主 HTTP 代理/菜单/设置）。

::: tip 想分享你写的插件？
先在 [Discussions Show and tell](https://github.com/WindChenhy/zilt/discussions/categories/show-and-tell) 发帖介绍（附 GitHub 仓库和使用示例），社区用过觉得稳定后，可提 Issue 申请收录进官方精选索引。
:::
