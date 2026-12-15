//! Zilt Phase 2 示例应用：配置驱动的窗口 + IPC + comptime 绑定 + dev 模式。

const std = @import("std");
const zilt = @import("zilt");
const app = @import("app_config");
const meta = @import("app_meta");
/// v0.6.0b：flavor overlay 的 window 默认值（构建期生成 patch）。
const flavor = @import("flavor_gen");

// v0.1.16：示例服务 —— 验证「Config 声明 → 框架驱动生命周期 → JS 可查状态」这条链路。
// 框架不解释 state 的含义，只负责 init/start 与逆序 stop/deinit 的时序。
var demo_service_state: u32 = 0;

fn demoServiceInit(state: *anyopaque) anyerror!void {
    const p: *u32 = @ptrCast(@alignCast(state));
    p.* += 1;
}

fn demoServiceDeinit(state: *anyopaque) void {
    _ = state;
}

pub fn main() !void {
    const config: zilt.Config = .{
        .commands = app.commands,
        .events = app.events,
        .assets = &app.assets,
        .security = app.security,
        // v0.7.0：demo 插件（进程外 MCP；构建产物 zig-out/plugins/demo——冒烟 c-plugin 回环）
        .plugins = &.{
            .{ .path = "zig-out/plugins/demo" },
            // v0.7.2：pilot-store 试点（KV 自持状态验证扩展点；内置 store 保持默认）
            .{ .path = "zig-out/plugins/pilot-store" },
        },
        // v0.6.0b：运行时身份跟随 flavor（数据目录/单实例/Toast AUMID 均由此派生）
        .app_id = meta.app_id,
        .single_instance_key = meta.single_instance_key,
        .title = comptime std.fmt.comptimePrint("{s} — v{s} 示例", .{ meta.app_name, meta.version }),
        .width = 960,
        .height = 700,
        .url = "https://zilt.app/index.html",
        // v0.1.16：服务注册表（框架 init/start，逆序 deinit；状态暴露给 window.zilt.services）
        .services = &.{
            .{
                .name = "demo",
                .state = @ptrCast(&demo_service_state),
                .init_fn = demoServiceInit,
                .deinit_fn = demoServiceDeinit,
                .scope = "demo:read",
            },
        },
        // v0.1.8：按窗口 label 持久化位置/尺寸/最大化/全屏；独立 WebView2 数据目录
        .persist_window_state = true,
        // v0.1.9/v0.1.10：WebView2 事件面 + Settings + 下载/权限 + 运行时 API
        .webview = .{
            // v0.11.4：on_new_window 策略钩子（app.js 冒烟注册 handler 拦截 window.open）
            .new_window = .hook,
            .permissions = .{ .clipboard = .allow, .notifications = .allow },
            .downloads = .{ .enabled = true, .show_dialog = false },
            .recover_renderer = true,
        },
        // v0.1.10：环境选项（UA/语言/代理/浏览器参数/通道）默认关闭，可按需开启
        .environment = .{},
        // v0.1.19：document-start 用户脚本（对齐 Tauri initialization_script）
        .init_scripts = &.{
            "window.__ziltInit = { version: window.zilt.version, at: Date.now() };",
        },
        // v0.1.24：应用自定义协议（/__proto/<name>/…）
        .protocols = &app.protocols,
        // v0.1.12：剪贴板变化事件 + OLE 自定义拖放格式
        .clipboard_change_event = true,
        // v0.3.5：DPAPI 加密 store（往返语义不变——get 自动解密；c-storage 断言兼容）
        .store_encrypted = true,
        // v0.3.10 C2：isolation pattern——invoke 经随机 origin 隔离 iframe 的
        // WebCrypto AES-256-GCM 密封（Zig 侧解密分发；明文 invoke 拒绝）。
        // 全部冒烟检查即在密封链路上跑 = 最强 E2E；demo 密钥仅测试用。
        .isolation = .{ .key_hex = app.iso_key_hex },
        .drag_formats = &.{"ZiltDemoFormat"},
        // 系统能力（Windows）
        // 图标：项目未指定 → 使用内置 Zig 官方图标（窗口/托盘/exe 资源）
        .tray = .{
            .tooltip = "Zilt — 点击显示/隐藏窗口",
            // v0.4.3 L6：托盘挂窗——左键 toggle 主窗口并贴托盘图标定位
            //（Linux XEmbed 取图标矩形；Windows Shell_NotifyIconGetRect）。
            // 右键菜单不受影响；scripts/linux/dev-tray-e2e.sh 实测此语义。
            .attach_window = "main",
            .menu = &.{
                .{ .label = "显示窗口", .id = "show-window" },
                .{ .label = "隐藏窗口", .id = "hide-window" },
                .{ .label = "-" },
                // v0.1.13：运行时勾选态由 window.zilt.menu 驱动
                .{ .label = "勾选示例", .id = "tray-check" },
                .{ .label = "新建窗口", .id = "new-window" },
                .{ .label = "关于 Zilt", .id = "about" },
                .{ .label = "-" },
                .{ .label = "退出", .id = "exit" },
            },
        },
        .close_to_tray = true,
        .single_instance = true,
        // 深链接 / 文件关联（HKCU per-user 注册；第二实例参数转发）
        .deep_link = .{
            .scheme = "zilt",
            .register = true,
            .file_ext = ".zilt",
        },
        .menu = &.{
            .{ .label = "文件", .items = &.{
                .{ .label = "新建窗口", .id = "new-window", .accel = "Ctrl+N" },
                .{ .label = "打开文件...", .id = "open", .accel = "Ctrl+O" },
                .{ .label = "-" },
                .{ .label = "退出", .id = "exit", .accel = "Alt+F4" },
            } },
            // v0.1.18：预定义角色菜单（copy/paste 等由框架直接执行；不带加速键，
            // 避免劫持 WebView 原生的 Ctrl+C/V 行为）
            .{ .label = "编辑", .items = &.{
                .{ .label = "撤销", .id = "edit.undo", .role = "undo" },
                .{ .label = "重做", .id = "edit.redo", .role = "redo" },
                .{ .label = "-" },
                .{ .label = "剪切", .id = "edit.cut", .role = "cut" },
                .{ .label = "复制", .id = "edit.copy", .role = "copy" },
                .{ .label = "粘贴", .id = "edit.paste", .role = "paste" },
                .{ .label = "删除", .id = "edit.delete", .role = "delete" },
                .{ .label = "全选", .id = "edit.selectAll", .role = "select_all" },
            } },
            .{ .label = "帮助", .items = &.{
                .{ .label = "关于 Zilt", .id = "about", .accel = "F1" },
            } },
        },
        .hotkeys = &.{
            .{ .id = "quick-note", .ctrl = true, .alt = true, .key = "N" },
            .{ .id = "reload-page", .ctrl = true, .alt = true, .key = "R" },
            .{ .id = "help", .key = "F7" },
        },
        // 自动更新器（E2E 用 ZILT_UPDATE_URL / ZILT_UPDATE_PK 环境变量覆盖）
        .update = .{
            .manifest_url = "https://updates.invalid/manifest.json",
            .public_key_hex = "0000000000000000000000000000000000000000000000000000000000000000",
            .current_version = "0.1.1",
            // v0.6.0b：更新通道跟随 flavor 身份（stable/beta/dev…）
            .channel = meta.channel,
        },
    };
    // v0.6.0b：window overlay 在编译期叠加到上面的基础窗口默认值
    try zilt.run(comptime flavor.window.apply(config));
}
