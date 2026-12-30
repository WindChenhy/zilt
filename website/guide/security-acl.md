# 安全模型与权限 ACL

Web 技术栈桌面框架最大的攻击面来自「页面内的任意 JS 都能调用原生后端接口」。Zilt 的默认模型是：**未在 ACL 中显式授权的命令、事件订阅与事件接收一律拒绝。**

## 1. Capability 白名单

在项目的 `src/app_config.zig` 中通过 `zilt.security.Options` 声明窗口/来源对应的权限能力：

```zig
const zilt = @import("zilt");

const base_security: zilt.security.Options = .{
    .capabilities = &.{
        .{
            .name = "main-local",
            .commands = &.{"greet", "pingBackend", "__zilt.window"},
            .events = &.{"menu", "hotkey"},
            .receive_events = &.{"menu", "hotkey"},
        },
    },
};

pub const security = base_security;
```

- `name`：能力集标识名。
- `commands`：允许调用的命令列表（模板默认 `"*"` 仅为本地开发便利，**上架分发建议收敛为显式列表**）。
- `events`：前端允许通过 `emit` 发送的事件名。
- `receive_events`：前端允许通过 `on` 订阅并接收的事件名。

模板默认同时叠加了 `zilt.config.json` 中对应 flavor 的安全补丁（`flavor.security.apply`），因此 `dev` / `prod` 环境可以拥有不同权限范围。

## 2. 远程内容与 Isolation Pattern

- 加载远程 URL（非应用内嵌资产来源）时，默认不继承本地页面的高权限 capability。
- Zilt 实现了类似 Tauri 的 **Isolation Pattern**：将不受信任的前端代码隔离在沙箱 iframe 中，跨边界消息由独立隔离上下文签名（sealed payload）后再转发给后端，降低 XSS 后直接驱动原生接口的风险。

## 3. 插件运行时权限

进程外插件在执行敏感操作（文件系统、通知、网络、Shell 等）时会触发权限检查，用户授权记录持久化保存在应用数据目录的 `plugin-acl.json`。前端可以在设置界面中查询和管理授权：

```js
// 查看当前待处理与已授予的权限
const perms = await window.zilt.plugins.permissions.list();

// 响应一次权限申请弹窗
await window.zilt.plugins.permissions.respond(id, true, { remember: true });

// 手动授予或撤销某插件的权限（kind + pattern 规则）
await window.zilt.plugins.permissions.grant('my-plugin', 'fs', 'read:$HOME/Documents/*');
await window.zilt.plugins.permissions.revoke('my-plugin', 'fs', 'read:$HOME/Documents/*');
```

## 4. 供应链与更新验签

- 差分更新与全量更新均校验 **ed25519 签名**与 **SHA-256 哈希**，应用前再次核对目标文件哈希。
- 官方维护多源插件 registry 索引，插件包安装前校验哈希与来源策略。

## 5. 安全披露纪律

发现安全漏洞时，**请勿创建公开 Issue、Discussion 或 PR**：

- 报告渠道：[GitHub 私有安全公告](https://github.com/WindChenhy/zilt/security/advisories/new)
- 详细规则与响应时间目标：[SECURITY.md](https://github.com/WindChenhy/zilt/blob/main/SECURITY.md)

> **审计状态如实说明**：Zilt 已完成内部深度安全审计并归档报告（见仓库 `docs/security/`），但**独立第三方商业安全外审目前尚未委托与执行**。对安全合规有硬性要求的生产环境请将此因素纳入评估。
