# ADR：v0.7 插件加载机制选型——进程外插件（MCP stdio）

> 状态：已采纳（2026-11-29，用户拍板）。关联：DESIGN_v0.7_plugins.md、ROADMAP D13。
> 备选方案均经评估后否决，理由与后果如下。

## 背景

Zilt 的能力面是「内置模块」形态（store/fs/http/sql/托盘/…编译进框架）；`services.Registry`
是**应用自定义**服务（v0.1.16），不是第三方扩展点。对标 Tauri（~30 官方插件 + `tauri add` +
权限模型）与 Wails（services，应用内），第三方插件生态是当前唯一重大结构缺口。

DESIGN_v0.5-v0.7_roadmap.md §6 Q2 留了三个候选：静态编译期注册 / 动态 dlopen / 进程外
（MCP·server 复用）。本 ADR 定案。

## 决策

**插件 = 独立进程**，通过 stdio 上的 MCP 子集协议与宿主通信；宿主内建 MCP 客户端侧，
把插件命令路由进既有 dispatch/ACL 链路。manifest 声明权限，未声明即拒绝（deny 优先）。

## 理由

1. **第三方分发是生态目标本身**——静态注册要求插件随应用重编译，第三方插件无法独立
   发布/升级；进程外插件的分发物是「manifest + 可执行/脚本入口 + 权限清单」，与应用构建解耦。
2. **语言无关**——插件可用任意语言实现（Zig/Go/Node/Python…），协议走 stdio JSON，
   与 Wails/Tauri 的「必须同语言」生态形成差异化。
3. **零新依赖**——宿主已有完整 MCP 面（`src/zilt/mcp.zig`：stdio JSON-RPC、tools/list、
   tools/call、工具级 ACL）与进程管理面（`process` 命令：spawn/kill/事件流）。插件侧
   只需实现 MCP server 子集（initialize/tools/list/tools/call），Node/Python 生态有现成 SDK。
4. **崩溃隔离 + 安全边界清晰**——插件崩溃不影响宿主；权限在宿主侧强制（deny 优先），
   插件进程拿不到超出 manifest 的能力（fs/http scope 经宿主代理校验，插件不直接持资源句柄）。
5. **Zig 无稳定 ABI** 是硬约束——任何「进程内加载第三方代码」的路线（dlopen 的 .so/.dll、
   运行时注册）都要求插件与宿主同编译器版本，跨版本脆断，实际不可分发。

## 被否方案

| 方案 | 否决理由 |
|---|---|
| 静态编译期注册 | 无法第三方独立分发（与生态目标冲突）；Tauri/Wails 均此形态，无差异化价值 |
| 动态 dlopen（.so/.dll） | Zig 无稳定 ABI → 插件必须与宿主同编译器版本；符号边界/内存所有权跨 ABI 脆断；加载恶意代码的安全面全暴露在宿主进程内 |

## 后果

- 插件命令路由：`pluginName.method` 进既有 dispatch，经 capability ACL（插件权限
  ∩ 应用 capability，deny 名单仍最先）；宿主对插件进程的调用走 MCP tools/call。
- 启动开销：插件进程懒启动（首个命令触达时 spawn）+ 空闲回收；冷启动成本由
  「插件存在时才有」承担，零插件应用零开销。
- 事件面：插件按 manifest 声明订阅事件，宿主经 MCP notification 转发（受限面）。
- 调试：插件 stderr 直通 zilt.log；宿主记录 spawn/exit/超时。
- **MAS 注意**：App Sandbox 下子进程策略需在 v0.7 的 MAS 切片里专项验证（com.apple.security
  entitlements 与子进程继承）；进程外模型在此处优于进程内（沙箱对子进程有明确规则）。
