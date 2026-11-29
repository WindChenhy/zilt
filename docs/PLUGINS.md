# Zilt 插件开发指南（v0.7）

> 进程外插件（ADR_v0.7_plugin_loading.md）：独立进程 + MCP stdio 行协议，语言无关。
> 配套：`zilt plugin new`（脚手架）/ `zilt plugin add`（git-based 安装）/ `zilt plugin check`（校验）。
> 参考实现：`plugins/demo`（Zig exe）、`plugins/pilot-store`（Node，自持状态试点）。

## 1. 快速开始

```sh
zilt plugin new my-plugin     # 生成 manifest + Node 入口 + bin shim + README
cd my-plugin                  # 编辑 bin/demo2.mjs 与 zilt-plugin.json
zilt plugin check my-plugin   # manifest + entry 校验（exit 0/1）
```

应用接入：`Config.plugins` 增 `.{ .path = "<插件目录>" }`；前端调用
`zilt.invoke("my-plugin.hello", { name: "zilt" })`（调用名 = `插件名.命令名`）。

第三方插件安装（git-based，零托管）：

```sh
zilt add windchenhy/zilt-plugins   # owner/repo → github（也可本地路径 / 任意 git URL）
# clone → 读 manifest.name → 落位 plugins/<name> → 打印权限注入提示（不自动改应用文件）
```

## 2. manifest（`zilt-plugin.json`）

| 字段 | 说明 |
|---|---|
| `name` | `[a-z][a-z0-9-]*`（≤32）；前端调用名前缀 |
| `version` | semver（恰三段，可带 `-pre`/`+build`） |
| `platforms` | `windows`/`linux`/`macos` 子集；声明的每个平台必须有 entry |
| `entry` | 各平台的可执行入口（相对插件根）；**Node 脚本直接给 `.mjs`/`.js`**（宿主 `{node, script}` 直 spawn）|
| `provides.commands` | 对前端暴露的命令名白名单（`tools/list` 返回的工具名必须 ⊆ 此清单，装载时校验）|
| `provides.events` | 插件可发出的事件白名单 |
| `subscribes` | 订阅的宿主事件（notification 转发）|
| `permissions.fs/http` | 插件声明的资源 scope（**宿主代理执行点待后续切片**；当前插件自持状态）|

未知字段拒绝（防漂移）；`deny_commands` 与 `provides` 冲突 → 拒绝装载。

## 3. 行协议（MCP stdio 子集）

一行一条 JSON-RPC（`\n` 分帧）。**每个响应必须单行**。

```
→ {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05",...}}
← {"jsonrpc":"2.0","id":1,"result":{...serverInfo...}}
→ {"jsonrpc":"2.0","method":"notifications/initialized"}      （通知，不回包）
→ {"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}
← {"jsonrpc":"2.0","id":2,"result":{"tools":[...]}}
→ {"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"hello","arguments":{...}}}
← {"jsonrpc":"2.0","id":3,"result":{"content":[{"type":"text","text":"<结果 JSON 字符串>"}]}}
```

规则：
- `result.content[0].text` = 命令结果 **JSON 字符串**（宿主原样回给 dispatch 解析）
- 工具调用超时 20s；插件 stderr 直通 `zilt.log`（`[plugin:<name>]` 前缀）
- 空闲回收（默认 120s）；应用退出 on_drop（SIGTERM → kill）

## 4. 安全模型（ACL 三层，deny 优先）

1. **装载校验**：manifest `provides` 与应用 `deny_commands` 冲突 → 拒绝装载
2. **调用拦截**：`deny_commands` 动态拦截（含 `插件名.*` 通配）
3. **路由白名单**：只允许 `provides.commands` 显式声明的命令；`tools/list` 多出的工具拒装

插件不直接持有宿主资源——fs/http 经宿主代理执行点（scope 校验在宿主），
该执行点为后续切片交付；当前插件如需状态请自持（pilot-store 模式）。

## 5. 生命周期

懒启动（首个命令触达时 spawn）→ initialize 握手（20s——新构建 exe 的
Defender 首扫描可达 2-10s）→ tools/list 校验 → 命令循环 → 空闲回收 / on_drop。

## 6. 已知边界

- 插件 `permissions.fs/http` 的宿主代理执行点未交付——试点自持状态
- 事件转发（宿主 → 插件 notification；插件 → 宿主 `provides.events`）已接线，
  事件面冒烟列后续切片
- macOS App Sandbox 下子进程策略随 v0.7.4 MAS 切片专项验证
