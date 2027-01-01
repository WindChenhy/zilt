//! macOS 后端（v0.4.4）：NSApplication + NSWindow + WKWebView + 资产 scheme + IPC。
//!
//! 传输约定与 Linux 一致：页面侧 `window.webkit.messageHandlers.zilt.postMessage`
//! 上来，Zig 侧用 `window.__ziltDeliver({...})` 下发（`ipc.runtime_js` 原样注入）。
//!
//! 无 Mac 硬件的开发闭环：`zig build -Dtarget=aarch64-macos` 用 `stubs/*.tbd`
//! 完成编译+链接；运行/截图由 CI `macos-15` 承担（见 `.github/workflows/macos.yml`）。
//!
//! 阶段限制（v0.4.4）：单窗口；菜单/托盘/通知/多窗口按 v0.4.5+ 推进。命令与事件
//! 直接走 `ipc.dispatch`（暂无 isolation/ACL——macOS 的安全面随 v0.4.6 补）。
const std = @import("std");
const log = @import("../../log.zig");
const sys = @import("../../sys.zig");
const ipc = @import("../../ipc.zig");
const webview = @import("../../webview.zig");
const asset_routes = @import("../../asset_routes.zig");
const protocol = @import("../../protocol.zig");
const inflate = @import("../../inflate.zig");
const builtin_cmds = @import("../../builtin.zig");
const bindings = @import("../../bindings.zig");
const Config = @import("../../config.zig").Config;
const config_mod = @import("../../config.zig");
const objc = @import("objc.zig");
const keychain = @import("keychain.zig");
const store_mod = @import("../../store.zig");
const system_api = @import("../../system_api.zig");
const updater = @import("../../updater.zig");
const patch_mod = @import("../../patch.zig");
const power = @import("../../power.zig");
const shell_mod = @import("../../shell.zig");
const sysinfo_mod = @import("../../sysinfo.zig");
const macos_sysinfo = @import("sysinfo.zig");
const plugin_host = @import("../../plugin_host.zig");
const plugin_sandbox = @import("../../plugin_sandbox.zig");
const plugin_acl = @import("../../plugin_acl.zig");
const plugin_manifest = @import("../../plugin_manifest.zig");
const menu_model = @import("../../menu_model.zig");
const fs_api = @import("../../fs_api.zig");
const security = @import("../../security.zig");
const acl_store = @import("../../acl_store.zig");
const fs_shared = @import("../../fs_shared.zig");
const http_shared = @import("../../http_shared.zig");
const mac_sqlite = @import("../../sqlite_ffi.zig");
const fs_watch_mod = @import("fs_watch.zig");
const launch_agent = @import("autostart.zig");
const keybinding = @import("../../keybinding.zig");
const geom = @import("../../window_geometry.zig");
const ws_std = @import("../../ws_std.zig");
const net = @import("../../net.zig");
const profile = @import("../../webview_profile.zig");
const binary_frame = @import("../../binary_frame.zig");
const builtin = @import("builtin");

const Id = objc.Id;
const Sel = objc.Sel;
const Class = objc.Class;

pub const platform_name = "macos";

/// 自有 scheme（与 Linux 同名同 host，前端资产 URL 跨平台一致）。
const scheme = "zilt";
const scheme_host = "app";

/// 冒烟探针：页面加载完成后注入，验证 runtime 注入 + JS→Zig 传输。
const probe_js =
    \\(async () => {
    \\  let greet = null, err = null, eval2 = null, evalErr = null, protoOk = false, protoErr = null;
    \\  try { greet = await window.zilt.invoke("greet", { name: "macos" }); }
    \\  catch (e) { err = String(e); }
    \\  try { eval2 = await window.zilt.eval("1+1"); }
    \\  catch (e) { evalErr = String(e); }
    \\  try {
    \\    // 同源路径式自定义协议（/__proto/<name>）；跨 scheme fetch 会被 WKWebView 拒绝。
    \\    const r = await fetch("/__proto/json");
    \\    const t = await r.text();
    \\    protoOk = r.status === 201 && t.indexOf('"proto":true') >= 0;
    \\  } catch (e) { protoErr = String(e); }
    \\  let chOk = false, chN = 0;
    \\  try {
    \\    await Promise.race([
    \\      new Promise(function(resolve) {
    \\        const ch = window.zilt.channel.create({
    \\          onmessage: function() { chN++; },
    \\          onclose: function(e) { chOk = (e == null) && chN === 3; resolve(true); },
    \\        });
    \\        window.zilt.invoke("streamDemo", { id: ch.id, count: 3 }).catch(function() { resolve(false); });
    \\      }),
    \\      new Promise(function(resolve) { setTimeout(function() { resolve(false); }, 2000); }),
    \\    ]);
    \\  } catch (e) { chOk = false; }
    \\  let binOk = false;
    \\  try {
    \\    const b = await window.zilt.binary.request(16 * 1024);
    \\    binOk = !!b && b.match === true && b.size === 16 * 1024;
    \\  } catch (e) { binOk = false; }
    \\  window.webkit.messageHandlers.zilt.postMessage({zilt:1,kind:"event",
    \\    name:"__zilt.macosProbe",
    \\    payload:{hasZilt: typeof window.zilt !== "undefined", greet: greet && greet.message || null,
    \\             err: err, eval2: eval2, evalErr: evalErr, protoOk: protoOk, protoErr: protoErr,
    \\             chOk: chOk, binOk: binOk, title: document.title, href: location.href}});
    \\})();
;

pub fn run(comptime config: Config) !void {
    const App = Backend(config);
    return App.main();
}

fn Backend(comptime config: Config) type {
    return struct {
        const Self = @This();

        /// 进程内单实例（v0.4.4 单窗口；多窗口改为 map<window_id, 窗口对象>）。
        var inst: Self = .{};

        alloc: std.mem.Allocator = std.heap.c_allocator,
        app: Id = undefined,
        window: Id = undefined,
        webview: Id = undefined,
        /// v0.10.7：主窗口已创建（list 查询不能在 undefined 上判断）
        window_ready: bool = false,
        page_loaded: bool = false,
        probe_sent: bool = false,
        ipc_seen: bool = false,
        ipc_ok: bool = false,
        wins: std.ArrayListUnmanaged(WinState) = .empty,
        next_win_id: u32 = 1,
        ev_moved: u32 = 0,
        ev_resized: u32 = 0,
        ev_focus: u32 = 0,
        ev_blur: u32 = 0,
        /// v0.10.7：windowMoved 去抖（0 = 关闭；对齐 Windows/Linux moveDebounce）
        move_debounce_ms: u32 = 0,
        last_move_ms: i64 = 0,
        /// v0.10.7：主窗口（id 0）的 simple_fullscreen 还原点（次要窗口放 WinState.saved）
        primary_saved: SavedFrame = .{},
        /// v0.10.7：`window.zilt.eval` 待回包表（rid → completion）
        eval_pending: std.AutoHashMapUnmanaged(i64, PendingEval) = .empty,
        next_eval_id: i64 = 1,
        last_dark: ?bool = null,
        vibrancy_view: ?Id = null,
        status_item: ?Id = null,
        pending_url: ?[]u8 = null,
        hotkey_ok: usize = 0,
        lock_fd: c_int = -1,
        inspectable: bool = false,
        downloads: std.ArrayListUnmanaged(DownloadRec) = .empty,
        /// v0.10.6：kqueue 目录监视（`.fs` 的 watch/unwatch；事件走 fsEvent）
        fs_watches: std.ArrayListUnmanaged(*fs_watch_mod.Watch) = .empty,
        next_fs_watch_id: i64 = 1,
        /// v0.10.6：WebSocket 连接（std.http.Client + ws.zig；事件走 wsEvent）
        ws_conns: std.ArrayListUnmanaged(*ws_std.Conn) = .empty,
        /// 已结束、待主线程 join+释放的连接（reader 线程不能自 join）
        ws_pending_free: std.ArrayListUnmanaged(*ws_std.Conn) = .empty,
        ws_free_mutex: std.atomic.Mutex = .unlocked,
        next_ws_id_seq: i64 = 1,
        download_seq: u64 = 0,
        smoke_ms: u32 = 0,
        /// v0.4.5：窗口控制探针结果（CI 硬断言）
        win_ops_ok: bool = false,
        assets: std.StringHashMapUnmanaged([]u8) = .empty,
        /// 跨线程 emit 队列（worker → 主线程 drain；WebKit 只允许主线程 eval）
        out_mutex: std.atomic.Mutex = .unlocked,
        out_queue: std.ArrayListUnmanaged(OutItem) = .empty,
        /// v0.5.6：store 子系统（appData/store.json + Keychain 加密；对齐 Linux v0.2.3/H3）
        storage_root: ?[]u8 = null,
        store: ?store_mod.Store = null,
        secret: ?keychain.KeychainLib = null,
        store_ok: bool = false,
        /// v0.10.4：ACL 运行时授权表（`{storage_root}/acl.json`；与 Linux/Windows 同语义）。
        /// 惰性初始化（`ensureAcl`）——`initStorage` 有两处提前返回，不能依赖它一定跑到。
        acl: acl_store.Grants = undefined,
        acl_ready: bool = false,
        /// v0.10.5：HTTP 请求 id 自增（`req.id == 0` 时分配；与 Linux/Windows 同语义）。
        next_http_id_seq: i64 = 1,
        /// v0.10.5：HTTP 冒烟探针（仅当 `ZILT_HTTP_PROBE_URL` 设置时触发，CI 用它打本机
        /// 静态 server）。异步结果由 worker 线程写、主线程读 → 用 atomic。
        http_probe_id: i64 = 0,
        http_probe_done: std.atomic.Value(bool) = .init(false),
        http_probe_ok: std.atomic.Value(bool) = .init(false),
        /// v0.5.7：更新器（复用 ed25519 核心 + .app 束整树 staging；对齐 Linux v0.4.x）
        updater_env: ?updater.Env = null,
        updater_url_override: ?[]u8 = null,
        updater_ok: bool = false,
        /// v1.0.1-i：Config.Update.auto_restart（暂存成功后自动拉起重启接力 helper）
        updater_auto_restart: bool = false,
        /// v0.5.8：系统事件观察者（NSWorkspace 电源/会话 + 分布式主题通知）
        system_observer: ?Id = null,
        workspace_notes: u32 = 0,
        theme_notes: u32 = 0,
        sys_probe_posted: bool = false,
        theme_logged: bool = false,
        /// v0.7.6：进程外插件宿主（Config.plugins 非空时装载）
        plugins: ?*plugin_host.Host = null,
        plugin_ok: bool = false,
        /// v0.8.2：Host 菜单注册表变化。initPlugins 在主线程装载，回调也可来自
        /// reader 线程；非主线程经 ZiltMainQueue 封送。
        plugin_menu_dirty: std.atomic.Value(bool) = .init(false),
        plugin_menu_workers: std.atomic.Value(usize) = .init(0),
        /// app/tray 菜单共用的 ObjC target（进程生命周期，避免 NSMenuItem 弱引用悬空）
        menu_delegate: ?Id = null,
        /// v1.0.1-c：NSApplication delegate（application:openFiles: → openFiles 事件）
        app_delegate: ?Id = null,
        /// v1.0.1-f：window.open 策略 hook 挂起请求（createWebViewWith... 返回 nil，
        /// 决策回传后 spawn/external；缺省/超时 fail-closed deny）
        pending_new_windows: std.ArrayListUnmanaged(PendingNewWindow) = .empty,
        next_new_window_id: i64 = 1,
        /// v1.0.1-i：二进制 IPC 帧化通道待发脚本队列（postBinary → drain 逐帧 evaluate）
        bin_queue: std.ArrayListUnmanaged(BinItem) = .empty,
        /// v1.0.1-h：CLI 截图模式（ZILT_SHOT_OUT；与 Windows zilt shot 同一环境契约）
        shot_out: ?[]u8 = null,
        shot_settle_ms: u32 = 500,
        shot_timeout_ms: u32 = 20000,
        shot_started: bool = false,
        shot_deadline: i64 = 0,
        /// dev 模式：ZILT_DEV_URL 直连前端 dev server / ZILT_DEV_PROXY 反代上游（与 Windows/Linux 对齐）
        dev_url: ?[]u8 = null,
        dev_proxy: ?[]u8 = null,
        /// 冒烟模式无 config.tray 时仍建立探针托盘菜单
        tray_probe: bool = false,
        /// v1.0.1-e：子 WebView 注册表（window_id 归属：0 = 主窗口；>0 = wins.id）
        children: std.ArrayListUnmanaged(ChildView) = .empty,
        next_child_id_seq: i64 = 1,
        /// v1.0.1-e：托盘附着窗口 label；主窗口固定 "main"（与 Windows/Linux 一致）
        main_label: []const u8 = "main",
        /// v1.0.1-e：冒烟探针结果（并入 window ops）
        probe_tray_attach_ok: bool = false,
        /// v1.0.1-e：attach_window 模式下的托盘菜单（不挂在 statusItem.menu 上，
        /// 由 trayAttachAction: 右键手动弹出；普通模式保持 statusItem.menu）
        tray_menu: ?Id = null,

        fn main() !void {
            inst.smoke_ms = parseSmokeMs(env("ZILT_SMOKE_TEST_MS"));
            log.initFileLog("zilt.log");
            // v1.0.1-i：重启接力拦截（`<exe> --zilt-restart <target>`）——与 Windows/Linux 同语义：
            // helper 等旧实例退出 → 拉起新版观察 3s → 失败回滚后退出，不进入 GUI 主流程。
            if (restartHelperTarget()) |target| {
                const t = inst.alloc.dupe(u8, target) catch null;
                if (t) |owned| {
                    defer inst.alloc.free(owned);
                    runRestartHelperMacos(owned);
                }
                std.process.exit(0);
            }
            log.print("[macos] platform=macos smoke_ms={d}", .{inst.smoke_ms});

            // v0.8.4：headless/server 模式（与 Windows/Linux 同一份实现）——在
            // NSApplication 初始化之前分流，无 WindowServer 也能跑 /zilt/ipc。
            if (env("ZILT_HEADLESS")) |raw| {
                if (std.mem.eql(u8, raw, "1")) {
                    return @import("../windows/headless.zig").run(config, std.heap.page_allocator);
                }
            }

            // v1.0.1-h：CLI 截图模式（`zilt shot` → ZILT_SHOT_OUT / SETTLE_MS / TIMEOUT_MS）
            if (env("ZILT_SHOT_OUT")) |p| {
                if (p.len > 0) {
                    inst.shot_out = inst.alloc.dupe(u8, p) catch null;
                    inst.shot_settle_ms = blk: {
                        const raw = env("ZILT_SHOT_SETTLE_MS") orelse break :blk 500;
                        break :blk std.fmt.parseInt(u32, raw, 10) catch 500;
                    };
                    inst.shot_timeout_ms = blk: {
                        const raw = env("ZILT_SHOT_TIMEOUT_MS") orelse break :blk 20000;
                        break :blk std.fmt.parseInt(u32, raw, 10) catch 20000;
                    };
                    if (inst.shot_timeout_ms < 1000) inst.shot_timeout_ms = 1000;
                    if (inst.shot_timeout_ms > 600_000) inst.shot_timeout_ms = 600_000;
                    if (inst.shot_settle_ms > 120_000) inst.shot_settle_ms = 120_000;
                    log.print("[shot] enabled out={s} settle={d}ms timeout={d}ms", .{ p, inst.shot_settle_ms, inst.shot_timeout_ms });
                }
            }

            // dev 模式环境变量覆盖（无需重新编译；与 Windows/Linux 同语义）
            if (env("ZILT_DEV_URL")) |u| {
                if (u.len > 0) {
                    inst.dev_url = inst.alloc.dupe(u8, u) catch null;
                    if (inst.dev_url) |d| log.print("[dev] ZILT_DEV_URL={s}", .{d});
                }
            }
            if (env("ZILT_DEV_PROXY")) |u| {
                if (u.len > 0) {
                    inst.dev_proxy = inst.alloc.dupe(u8, u) catch null;
                    if (inst.dev_proxy) |d| {
                        if (inst.dev_url != null) log.print("[dev] ZILT_DEV_PROXY 与 ZILT_DEV_URL 同时设置：反代优先", .{});
                        log.print("[dev] ZILT_DEV_PROXY={s}", .{d});
                    }
                }
            }

            inst.app = msg0(Id, objc.cls("NSApplication"), "sharedApplication");
            // NSApplicationActivationPolicyRegular = 0：无 .app bundle 也能进 Dock/前台
            _ = msg1(bool, inst.app, "setActivationPolicy:", @as(c_long, 0));
            // 所有模式都先显式 finishLaunching：后续 registerClasses / createWebView
            // 需要 WebKit 类已就绪（WKWebViewConfiguration 等），否则 objc.cls 会 panic
            // （正常模式此前只依赖 [NSApp run] 内部调用，但 createWebView 早于 run）。
            // 冒烟/截图模式不走 [NSApp run]，也依赖这里的显式调用。finishLaunching 幂等。
            msg0(void, inst.app, "finishLaunching");
            log.print("[macos] NSApplication ready (policy=regular)", .{});
            registerClasses();
            // v1.0.1-c：设置 NSApplication delegate——Finder 双击/拖到 Dock 打开关联文件时
            // 系统调用 application:openFiles:，后端转发为 openFiles 事件（{files:[...]}）。
            inst.app_delegate = objc.allocInit(objc.cls("ZiltAppDelegate"));
            _ = msg1(void, inst.app, "setDelegate:", inst.app_delegate);
            // v0.5.8：单实例锁先于菜单/托盘/热键——第二实例不该先建一遍托盘再退出
            if (config.single_instance and !inst.acquireSingleLock()) {
                log.print("[macos] single instance: lock held, exiting", .{});
                return;
            }
            inst.buildMenu();
            inst.setupTray(inst.smoke_ms != 0);
            inst.captureDeepLink();
            _ = inst.registerHotkeys();
            try inst.createWindow();
            try inst.createWebView();
            inst.initStorage();
            // v0.10.4：ACL 授权表就绪（storage_root 此时已定，路径可解析）
            inst.ensureAcl();
            // v0.10.4：fs scope 根目录（Library/Caches、Preferences 等不会自动存在）
            fs_shared.ensureRoots(inst.fsEnv());
            inst.initUpdater();
            // v0.7.6：插件宿主（依赖 storage_root 提供 appData scope 根）
            inst.initPlugins();
            inst.installSystemObservers();
            inst.last_dark = inst.isDarkAppearance();

            if (inst.shot_out != null) {
                // v1.0.1-h：CLI 截图模式（有界 runloop 等页面就绪 + settle 后抓图落盘退出）
                inst.shotLoop();
                return;
            }
            if (inst.smoke_ms == 0) {
                // 正常应用：交给 NSApp runloop（阻塞至退出）
                msg0(void, inst.app, "run");
                inst.stopPlugins();
                return;
            }
            try inst.smokeLoop();
            log.print("[macos] smoke cleanup start", .{});
            inst.stopPlugins();
            log.print("[macos] smoke cleanup done", .{});
        }

        // ------------------------------------------------------------------
        // 窗口 / WebView
        // ------------------------------------------------------------------
        const Rect = extern struct { x: f64, y: f64, w: f64, h: f64 };

        /// v0.4.5 多窗口：主窗口沿用 window/webview 字段，附加窗口进 wins（id 从 1 起）
        /// v0.10.7：simple_fullscreen 进入前的 styleMask / frame（mask=null 表示不在该模式）
        const SavedFrame = struct {
            mask: ?c_ulong = null,
            x: f64 = 0,
            y: f64 = 0,
            w: f64 = 0,
            h: f64 = 0,
        };

        const PendingNewWindow = struct {
            id: i64,
            url: []u8,
        };

        /// v1.0.1-e：子 WebView（`window.zilt.webviews.*`）
        const ChildView = struct {
            id: i64,
            window_id: u32,
            webview: Id,
            partition: ?[]u8 = null,
            user_agent: ?[]u8 = null,
            browser_accelerators: bool = true,
            x: i32 = 0,
            y: i32 = 0,
            width: i32 = 0,
            height: i32 = 0,
        };

        /// v1.0.1-e：每窗 WebView 数据存储/代理选项
        const WebViewOpts = struct {
            incognito: bool = false,
            partition: ?[]const u8 = null,
            proxy: ?[]const u8 = null,
        };

        const WinState = struct {
            id: u32,
            win: Id,
            webview: Id,
            saved: SavedFrame = .{},
            // v1.0.1-d：window.create 选项 → 失焦隐藏 / 溢出夹取 / 窗口级按键绑定
            hide_on_focus_lost: bool = false,
            prevent_overflow: bool = false,
            key_bindings: []const Config.Hotkey = &.{},
            // v1.0.1-e：窗口 label（tray.attach_window 匹配用）/ 形状 mask
            label: []const u8 = &.{},
            mask_layer: ?Id = null,
        };

        /// v0.10.7：`window.zilt.eval` 的待回包（JS 侧 postMessage 回传，避免 block ABI）
        const PendingEval = struct {
            window_id: u32,
            completion: webview.Completion,
        };

        /// v0.8.2：菜单来源（app 菜单 vs 托盘菜单），决定点击 selector。
        const MenuSelector = enum { app_menu, tray_menu };

        /// 跨线程投递项（带目标窗口，drain 时按窗 eval）
        const OutItem = struct {
            window_id: u32,
            json: []u8,
        };

        /// v1.0.1-i：二进制帧待发脚本（每条 = `window.__ziltBinaryFrame(ad, '<b64>')`）
        const BinItem = struct {
            window_id: u32,
            script: []u8,
        };

        /// v0.4.5 外观：标题栏三态 + 透明（config 驱动）
        ///   standard：系统默认；overlay：摘 titled + FullSizeContentView（内容顶到红绿灯）；
        ///   transparent：标题栏透明；config.transparent 额外关 opaque 并设透明背景。
        fn boundsOf(view: Id) NSRect {
            return structMsg(NSRect, view, "bounds");
        }

        /// 窗口材质：NSVisualEffectView 垫在 webview 下面（config.vibrancy；冒烟强制 sidebar）
        fn applyVibrancy(self: *Self) void {
            const v: config_mod.Vibrancy = config.vibrancy orelse blk: {
                if (self.smoke_ms != 0) break :blk config_mod.Vibrancy.sidebar;
                return;
            };
            const material: c_long = switch (v) {
                .sidebar => 7,
                .hud => 13,
                .window => 12,
            };
            const content = msg0(Id, self.window, "contentView");
            const ev = objc.allocInit(objc.cls("NSVisualEffectView"));
            _ = msg1(void, ev, "setMaterial:", material);
            _ = msg1(void, ev, "setBlendingMode:", @as(c_long, 0));
            _ = msg1(void, ev, "setState:", @as(c_long, 1));
            const b = boundsOf(content);
            _ = objc.msgSend(*const fn (Id, Sel, NSRect) callconv(.c) void)(ev, objc.sel("setFrame:"), b);
            _ = objc.msgSend(*const fn (Id, Sel, Id, c_long, ?Id) callconv(.c) void)(
                content,
                objc.sel("addSubview:positioned:relativeTo:"),
                ev,
                -1, // NSWindowBelow
                self.webview,
            );
            _ = msg1(void, self.window, "setOpaque:", false);
            self.vibrancy_view = ev;
            log.print("[macos] vibrancy applied material={d}", .{material});
        }

        fn statePath(_: *Self, buf: []u8) ?[]const u8 {
            const home_z = std.c.getenv("HOME") orelse return null;
            return std.fmt.bufPrint(buf, "{s}/.zilt-window-{s}.json", .{ std.mem.span(home_z), config.app_id }) catch null;
        }

        /// 关窗/退出时写当前 frame（走 Foundation，避开 std.Io 差异）
        fn saveWindowState(self: *Self) bool {
            var buf: [512]u8 = undefined;
            const path = self.statePath(&buf) orelse return false;
            const f = frameOf(self.window);
            var out: [128]u8 = undefined;
            const body = std.fmt.bufPrint(&out, "{d} {d} {d} {d}\n", .{
                toI32(f.origin.x), toI32(f.origin.y), dimToU32(f.size.w), dimToU32(f.size.h),
            }) catch return false;
            return objc.msgSend(*const fn (Id, Sel, Id, bool, c_ulong, ?Id) callconv(.c) bool)(
                objc.nsString(body.ptr, body.len),
                objc.sel("writeToFile:atomically:encoding:error:"),
                objc.nsString(path.ptr, path.len),
                true,
                4, // NSUTF8StringEncoding
                null,
            );
        }

        fn loadWindowState(self: *Self) ?[4]i32 {
            var buf: [512]u8 = undefined;
            const path = self.statePath(&buf) orelse return null;
            const ns = objc.msgSend(*const fn (Id, Sel, Id, c_ulong, ?Id) callconv(.c) ?Id)(
                objc.cls("NSString"),
                objc.sel("stringWithContentsOfFile:encoding:error:"),
                objc.nsString(path.ptr, path.len),
                4,
                null,
            ) orelse return null;
            const cs = msg0(?[*:0]const u8, ns, "UTF8String") orelse return null;
            const text = std.mem.span(cs);
            var it = std.mem.tokenizeAny(u8, text, " \n\r");
            var vals: [4]i32 = .{ 0, 0, 0, 0 };
            var i: usize = 0;
            while (it.next()) |tok| : (i += 1) {
                if (i >= 4) break;
                vals[i] = std.fmt.parseInt(i32, tok, 10) catch 0;
            }
            if (i < 4) return null;
            return vals;
        }

        // ------------------------------------------------------------------
        // v0.5.6 存储子系统（appData/store.json + Keychain 加密；对齐 Linux）
        // ------------------------------------------------------------------

        /// 应用数据根：~/Library/Application Support/<app_id>
        fn appDataRoot(self: *Self) ?[]u8 {
            const home_z = std.c.getenv("HOME") orelse return null;
            return std.fmt.allocPrint(self.alloc, "{s}/Library/Application Support/{s}", .{ std.mem.span(home_z), config.app_id }) catch null;
        }

        /// 递归建目录（NSFileManager withIntermediateDirectories:YES）
        fn makeDirPath(_: *Self, path: []const u8) void {
            const fm = msg0(Id, objc.cls("NSFileManager"), "defaultManager");
            _ = objc.msgSend(*const fn (Id, Sel, Id, bool, ?Id, ?Id) callconv(.c) bool)(
                fm,
                objc.sel("createDirectoryAtPath:withIntermediateDirectories:attributes:error:"),
                objc.nsString(path.ptr, path.len),
                true,
                null,
                null,
            );
        }

        /// 读文本文件（Foundation stringWithContentsOfFile，同 loadWindowState）
        fn readTextFile(self: *Self, path: []const u8) ?[]u8 {
            const ns = objc.msgSend(*const fn (Id, Sel, Id, c_ulong, ?Id) callconv(.c) ?Id)(
                objc.cls("NSString"),
                objc.sel("stringWithContentsOfFile:encoding:error:"),
                objc.nsString(path.ptr, path.len),
                4,
                null,
            ) orelse return null;
            const cs = msg0(?[*:0]const u8, ns, "UTF8String") orelse return null;
            return self.alloc.dupe(u8, std.mem.span(cs)) catch null;
        }

        /// 写文本文件（Foundation writeToFile:atomically:，同 persistStore）。
        fn writeTextFile(_: *Self, path: []const u8, data: []const u8) bool {
            return objc.msgSend(*const fn (Id, Sel, Id, bool, c_ulong, ?Id) callconv(.c) bool)(
                objc.nsString(data.ptr, data.len),
                objc.sel("writeToFile:atomically:encoding:error:"),
                objc.nsString(path.ptr, path.len),
                true,
                4,
                null,
            );
        }

        /// run() 早期一次：钥匙串开关 + storage_root + store.json 载入。
        fn initStorage(self: *Self) void {
            if (config.store_encrypted) {
                if (keychain.open()) |lib| {
                    self.secret = lib;
                    log.print("[store] keychain enabled (encrypted store)", .{});
                } else {
                    log.print("[store] store_encrypted=true but keychain unavailable -> plaintext fallback", .{});
                }
            }
            if (self.storage_root != null) return;
            const root = self.appDataRoot() orelse {
                log.print("[store] app data root unavailable — store disabled", .{});
                return;
            };
            self.makeDirPath(root);
            self.storage_root = root;
            var st = store_mod.Store.init(self.alloc);
            const store_path = std.fmt.allocPrint(self.alloc, "{s}/store.json", .{root}) catch null;
            if (store_path) |sp| {
                defer self.alloc.free(sp);
                if (self.readTextFile(sp)) |bytes| {
                    defer self.alloc.free(bytes);
                    st.fromJson(bytes) catch |err| log.print("[store] parse failed: {s}（从空表开始）", .{@errorName(err)});
                }
            }
            self.store = st;
            log.print("[store] ready ({d} keys) {s}/store.json", .{ st.count(), root });
        }

        // ------------------------------------------------------------------
        // v0.10.4：ACL 运行时授权（此前 macOS 无任何 ACL 强制）
        // ------------------------------------------------------------------

        /// 惰性初始化 ACL 授权表。`initStorage` 有两处提前返回（storage_root 已存在 /
        /// appDataRoot 不可用），因此不能依赖它一定跑到；未就绪时用空表 + 无持久化，
        /// 启用 ACL 时 fail-closed（与 Linux/Windows 载入失败同结果）。
        fn ensureAcl(self: *Self) void {
            if (self.acl_ready) return;
            self.acl_ready = true;
            const path = if (self.storage_root) |root|
                std.fmt.allocPrint(self.alloc, "{s}/acl.json", .{root}) catch null
            else
                null;
            self.acl = acl_store.Grants.init(self.alloc, self.aclIo(), path);
            self.acl.ensureLoaded();
        }

        fn aclIo(self: *Self) acl_store.Io {
            return .{ .ctx = @ptrCast(self), .read_fn = aclRead, .write_fn = aclWrite };
        }

        /// 薄适配：`readTextFile` / `writeTextFile` 是 `*Self` 方法，acl_store 要 `*anyopaque`。
        /// 读侧沿用 `self.alloc`（与 Grants.alloc 同一个，free 配对）。
        fn aclRead(ctx: *anyopaque, alloc: std.mem.Allocator, path: []const u8) ?[]u8 {
            _ = alloc;
            const self: *Self = @ptrCast(@alignCast(ctx));
            return self.readTextFile(path);
        }

        fn aclWrite(ctx: *anyopaque, path: []const u8, data: []const u8) bool {
            const self: *Self = @ptrCast(@alignCast(ctx));
            return self.writeTextFile(path, data);
        }

        /// 与 Linux / Windows 的 `aclAllowed` 同语义（委托 security.scopeAllowedWith）。
        fn aclAllowed(self: *Self, kind: []const u8, resource: []const u8) bool {
            self.ensureAcl();
            return self.acl.allowed(config.security, kind, resource);
        }

        // ------------------------------------------------------------------
        // v0.10.4：受限文件访问（`.fs`；此前 macOS systemEntry 无 fs 分支）
        // ------------------------------------------------------------------

        /// 桌面 scope → macOS 目录约定（非 app 私有 scope 由 ACL 把关）。
        ///   appData    → ~/Library/Application Support/<app_id>（与 store.json 同根）
        ///   appConfig  → ~/Library/Preferences/<app_id>
        ///   appCache   → ~/Library/Caches/<app_id>
        ///   home       → $HOME
        ///   desktop/documents/downloads/pictures/videos → $HOME/<fs_api.userSubdir>
        ///   temp       → $TMPDIR（回退 /tmp）
        ///   exe        → 应用可执行文件所在目录（.app 束内）
        fn fsRoot(ctx: *anyopaque, alloc: std.mem.Allocator, scope: fs_api.Scope) ?[]u8 {
            const self: *Self = @ptrCast(@alignCast(ctx));
            const home_z = std.c.getenv("HOME") orelse return null;
            const home = std.mem.span(home_z);
            return switch (scope) {
                // appDataRoot 用 self.alloc 分配；这里转成调用方 alloc——
                // fs_shared 用同一个 alloc free root，分配器必须一致。
                .app_data => blk: {
                    const r = self.appDataRoot() orelse break :blk null;
                    defer self.alloc.free(r);
                    break :blk alloc.dupe(u8, r) catch null;
                },
                .app_config => std.fmt.allocPrint(alloc, "{s}/Library/Preferences/{s}", .{ home, config.app_id }) catch null,
                .app_cache => std.fmt.allocPrint(alloc, "{s}/Library/Caches/{s}", .{ home, config.app_id }) catch null,
                .home => alloc.dupe(u8, home) catch null,
                .desktop, .documents, .downloads, .pictures, .videos => blk: {
                    const sub = fs_api.userSubdir(scope) orelse break :blk null;
                    break :blk std.fmt.allocPrint(alloc, "{s}/{s}", .{ home, sub }) catch null;
                },
                .temp => blk: {
                    const tmp_z = std.c.getenv("TMPDIR");
                    const base = if (tmp_z) |t| std.mem.span(t) else "/tmp";
                    break :blk std.fmt.allocPrint(alloc, "{s}/{s}", .{ base, config.app_id }) catch null;
                },
                .exe => blk: {
                    const exe = std.process.executablePathAlloc(fs_shared.sharedIo(), self.alloc) catch break :blk null;
                    defer self.alloc.free(exe);
                    const dir = std.fs.path.dirname(exe) orelse break :blk null;
                    break :blk alloc.dupe(u8, dir) catch null;
                },
            };
        }

        fn fsEnv(self: *Self) fs_shared.Env {
            self.ensureAcl();
            return .{
                .alloc = self.alloc,
                .ctx = @ptrCast(self),
                .resolve_root = fsRoot,
                .available = &fs_shared.desktop_scopes,
                .acl = &self.acl,
                .security_options = config.security,
            };
        }

        /// 原子落盘（Foundation writeToFile:atomically:，同 saveWindowState）。
        fn persistStore(self: *Self) void {
            const root = self.storage_root orelse return;
            const st = if (self.store) |*v| v else return;
            const json = st.toJson(self.alloc) catch return;
            defer self.alloc.free(json);
            const path = std.fmt.allocPrint(self.alloc, "{s}/store.json", .{root}) catch return;
            defer self.alloc.free(path);
            const ok = objc.msgSend(*const fn (Id, Sel, Id, bool, c_ulong, ?Id) callconv(.c) bool)(
                objc.nsString(json.ptr, json.len),
                objc.sel("writeToFile:atomically:encoding:error:"),
                objc.nsString(path.ptr, path.len),
                true,
                4,
                null,
            );
            if (!ok) log.print("[store] persist failed", .{});
        }

        fn runStoreOp(self: *Self, op: system_api.StoreOp, alloc: std.mem.Allocator) !system_api.Result {
            const st = if (self.store) |*v| v else return error.StoreNotAvailable;
            switch (op) {
                .get => |key| {
                    const v = st.get(key) orelse return .{ .json = try alloc.dupe(u8, "null") };
                    // `secret:` 标记 → 值在钥匙串（Keychain lookup）
                    if (std.mem.startsWith(u8, v, keychain.marker)) {
                        const lib = self.secret orelse return error.KeyringUnavailable;
                        const got = keychain.lookupValue(&lib, alloc, config.app_id, key) orelse return error.KeyringUnavailable;
                        defer alloc.free(got);
                        return .{ .json = try std.json.Stringify.valueAlloc(alloc, got, .{}) };
                    }
                    return .{ .json = try std.json.Stringify.valueAlloc(alloc, v, .{}) };
                },
                .set => |kv| {
                    // 加密模式 + 钥匙串 → 值进钥匙串，store.json 落标记
                    if (self.secret) |*lib| {
                        keychain.storeValue(lib, config.app_id, kv.key, kv.value) catch |err| {
                            log.print("[store] keychain store failed: {s} -> plaintext fallback", .{@errorName(err)});
                            try st.set(kv.key, kv.value);
                            self.persistStore();
                            return .{ .ok = true };
                        };
                        try st.set(kv.key, keychain.marker);
                        self.persistStore();
                        return .{ .ok = true };
                    }
                    try st.set(kv.key, kv.value);
                    self.persistStore();
                    return .{ .ok = true };
                },
                .remove => |key| {
                    const removed = st.remove(key);
                    if (removed) {
                        if (self.secret) |*lib| _ = keychain.deleteValue(lib, config.app_id, key);
                        self.persistStore();
                    }
                    return .{ .ok = removed };
                },
                .keys => {
                    const keys = try st.keys(alloc);
                    defer alloc.free(keys);
                    return .{ .json = try std.json.Stringify.valueAlloc(alloc, keys, .{}) };
                },
                .all => return .{ .json = try st.toJson(alloc) },
            }
        }

        fn stateForWindow(self: *Self, win: Id) ?*WinState {
            for (self.wins.items) |*it| {
                if (it.win == win) return it;
            }
            return null;
        }

        /// v1.0.1-d：prevent_overflow——把窗口夹回所在屏幕的 visibleFrame；发生夹取返回 true。
        fn enforcePreventOverflow(self: *Self, win: Id) bool {
            const st = self.stateForWindow(win) orelse return false;
            if (!st.prevent_overflow) return false;
            const screen = msg0(?Id, win, "screen") orelse (msg0(?Id, objc.cls("NSScreen"), "mainScreen") orelse return false);
            const vis = structMsg(NSRect, screen, "visibleFrame");
            const f = frameOf(win);
            const cur = geom.Rect{ .x = f.origin.x, .y = f.origin.y, .w = f.size.w, .h = f.size.h };
            const clamped = geom.clampToVisible(cur, .{
                .x = vis.origin.x,
                .y = vis.origin.y,
                .w = vis.size.w,
                .h = vis.size.h,
            });
            if (@abs(clamped.x - cur.x) < 0.001 and @abs(clamped.y - cur.y) < 0.001 and
                @abs(clamped.w - cur.w) < 0.001 and @abs(clamped.h - cur.h) < 0.001) return false;
            setFrame(win, .{
                .origin = .{ .x = clamped.x, .y = clamped.y },
                .size = .{ .w = clamped.w, .h = clamped.h },
            });
            return true;
        }

        /// v1.0.1-d：从窗口边缘拖拽缩放。AppKit 无公开 startResize API，这里在
        /// 主线程用 nextEventMatchingMask 跟踪鼠标拖动/抬起，按绝对鼠标位移调整 frame。
        fn startResizeDragging(self: *Self, win: Id, edge: []const u8) bool {
            if (std.mem.indexOfAny(u8, edge, "nsew") == null) return false;
            const start_rect = frameOf(win);
            const base = geom.Rect{
                .x = start_rect.origin.x,
                .y = start_rect.origin.y,
                .w = start_rect.size.w,
                .h = start_rect.size.h,
            };
            const start_pt = structMsg(Pt, objc.cls("NSEvent"), "mouseLocation");
            const mode = objc.nsStringZ("kCFRunLoopDefaultMode");
            const distant = msg0(Id, objc.cls("NSDate"), "distantFuture");
            // NSLeftMouseDragged(6) | NSLeftMouseUp(2)
            const mask: c_ulong = (@as(c_ulong, 1) << 6) | (@as(c_ulong, 1) << 2);
            while (true) {
                const pool = objc.objc_autoreleasePoolPush();
                defer objc.objc_autoreleasePoolPop(pool);
                const ev = objc.msgSend(*const fn (Id, Sel, c_ulong, Id, Id, bool) callconv(.c) ?Id)(
                    self.app,
                    objc.sel("nextEventMatchingMask:untilDate:inMode:dequeue:"),
                    mask,
                    distant,
                    mode,
                    true,
                ) orelse break;
                const cur = structMsg(Pt, objc.cls("NSEvent"), "mouseLocation");
                const next = geom.resizeByEdge(base, edge, cur.x - start_pt.x, cur.y - start_pt.y, 120, 80);
                setFrame(win, .{
                    .origin = .{ .x = next.x, .y = next.y },
                    .size = .{ .w = next.w, .h = next.h },
                });
                const typ: c_ulong = msg0(c_ulong, ev, "type");
                if (typ == 2) break; // NSLeftMouseUp
            }
            log.print("[macos] resize_dragging done edge={s}", .{edge});
            return true;
        }

        /// v1.0.1-d：窗口级按键绑定匹配（keyDown / performKeyEquivalent）。
        fn handleWindowKeyBinding(self: *Self, win: Id, event: Id) bool {
            const st = self.stateForWindow(win) orelse return false;
            if (st.key_bindings.len == 0) return false;
            const typ: c_ulong = msg0(c_ulong, event, "type");
            if (typ != 10) return false; // NSKeyDown
            // NSEventModifierFlagShift/Control/Option/Command = 1<<17..1<<20
            const flags: c_ulong = msg0(c_ulong, event, "modifierFlags");
            const mods = keybinding.Mods{
                .shift = (flags & (1 << 17)) != 0,
                .ctrl = (flags & (1 << 18)) != 0,
                .alt = (flags & (1 << 19)) != 0,
                .win = (flags & (1 << 20)) != 0,
            };
            var kb_buf: [8]u8 = undefined;
            const key: []const u8 = blk: {
                const chars = msg0(?Id, event, "charactersIgnoringModifiers") orelse break :blk "";
                const cs = msg0(?[*:0]const u8, chars, "UTF8String") orelse break :blk "";
                const text = std.mem.span(cs);
                if (text.len == 1) break :blk text;
                const kc: c_ulong = msg0(c_ulong, event, "keyCode");
                const fn_key = fnKeyName(@intCast(kc)) orelse break :blk text;
                @memcpy(kb_buf[0..fn_key.len], fn_key);
                break :blk kb_buf[0..fn_key.len];
            };
            const matched = keybinding.match(st.key_bindings, key, mods) orelse return false;
            const id_json = std.json.Stringify.valueAlloc(self.alloc, matched, .{}) catch return false;
            defer self.alloc.free(id_json);
            const payload = std.fmt.allocPrint(self.alloc, "{{\"id\":{s}}}", .{id_json}) catch return false;
            defer self.alloc.free(payload);
            log.print("[keybinding] {s}", .{matched});
            self.emitWindowEvent(st.id, "windowKeyBinding", payload);
            return true;
        }

        fn fnKeyName(kc: u16) ?[]const u8 {
            return switch (kc) {
                122 => "F1",
                120 => "F2",
                99 => "F3",
                118 => "F4",
                96 => "F5",
                97 => "F6",
                98 => "F7",
                100 => "F8",
                101 => "F9",
                109 => "F10",
                103 => "F11",
                111 => "F12",
                else => null,
            };
        }

        fn onWindowKeyEquivalent(win: Id, _: Sel, event: Id) callconv(.c) bool {
            if (inst.handleWindowKeyBinding(win, event)) return true;
            const impl = superImplementation("NSWindow", "performKeyEquivalent:") orelse return false;
            const f: *const fn (Id, Sel, Id) callconv(.c) bool = @ptrCast(@alignCast(impl));
            return f(win, objc.sel("performKeyEquivalent:"), event);
        }

        fn onWindowKeyDown(win: Id, _: Sel, event: Id) callconv(.c) void {
            if (inst.handleWindowKeyBinding(win, event)) return;
            const impl = superImplementation("NSWindow", "keyDown:") orelse return;
            const f: *const fn (Id, Sel, Id) callconv(.c) void = @ptrCast(@alignCast(impl));
            f(win, objc.sel("keyDown:"), event);
        }

        /// v1.0.1-f：WKUIDelegate 新窗口请求——按 config.webview.new_window 四态处理；
        /// 一律返回 nil（不交给 WebKit 建裸窗口），new_window 由框架自建 Zilt 窗口。
        fn onCreateWebView(_: Id, _: Sel, _: Id, _: Id, action: Id, _: Id) callconv(.c) ?Id {
            return inst.handleCreateWebView(action);
        }

        fn handleCreateWebView(self: *Self, action: Id) ?Id {
            const req = msg0(?Id, action, "request") orelse return null;
            const url_obj = msg0(?Id, req, "URL") orelse return null;
            const url_ns = msg0(?Id, url_obj, "absoluteString") orelse return null;
            const cs = msg0(?[*:0]const u8, url_ns, "UTF8String") orelse return null;
            const url = std.mem.span(cs);
            const policy = config.webview.new_window;
            log.print("[new-window] {s} -> {s}", .{ url, @tagName(policy) });
            switch (policy) {
                .deny => self.emitNewWindowEvent(url, "deny", null),
                .external => {
                    self.emitNewWindowEvent(url, "external", null);
                    if (url.len != 0) self.openShellTarget(.{ .url = url }) catch {};
                },
                .new_window => {
                    self.emitNewWindowEvent(url, "new_window", null);
                    self.spawnPolicyWindow(url);
                },
                .hook => {
                    const url_copy = self.alloc.dupe(u8, url) catch return null;
                    const rid = self.next_new_window_id;
                    self.next_new_window_id += 1;
                    self.pending_new_windows.append(self.alloc, .{ .id = rid, .url = url_copy }) catch {
                        self.alloc.free(url_copy);
                        return null;
                    };
                    self.emitNewWindowEvent(url, "hook", rid);
                },
            }
            return null;
        }

        fn emitNewWindowEvent(self: *Self, url: []const u8, policy: []const u8, request_id: ?i64) void {
            const uj = std.json.Stringify.valueAlloc(self.alloc, url, .{}) catch return;
            defer self.alloc.free(uj);
            const payload = if (request_id) |rid|
                std.fmt.allocPrint(
                    self.alloc,
                    "{{\"url\":{s},\"policy\":\"{s}\",\"request_id\":{d},\"is_user_initiated\":false}}",
                    .{ uj, policy, rid },
                ) catch return
            else
                std.fmt.allocPrint(
                    self.alloc,
                    "{{\"url\":{s},\"policy\":\"{s}\",\"is_user_initiated\":false}}",
                    .{ uj, policy },
                ) catch return;
            defer self.alloc.free(payload);
            self.emitWindowEvent(0, webview.Event.new_window, payload);
        }

        /// 策略/钩子决定新建窗口：用框架窗口（ZiltWindow + WKWebView）加载目标 URL。
        fn spawnPolicyWindow(self: *Self, url: []const u8) void {
            if (url.len == 0) return;
            const url_copy = self.alloc.dupe(u8, url) catch return;
            defer self.alloc.free(url_copy);
            _ = spawnWindowEntry(@ptrCast(self), .{
                .title = config.title,
                .width = config.width,
                .height = config.height,
                .url = url_copy,
            }) catch |e| {
                log.print("[new-window] spawn failed: {s}", .{@errorName(e)});
            };
        }

        fn superImplementation(super_name: [*:0]const u8, sel_name: [*:0]const u8) ?*const anyopaque {
            const c = objc.cls(super_name);
            const m = objc.class_getInstanceMethod(c, objc.sel(sel_name)) orelse return null;
            return objc.method_getImplementation(m);
        }

        /// v1.0.1-d：autostart（LaunchAgent plist）；返回 {enabled, command} 状态。
        fn runAutostartOp(self: *Self, op: system_api.AutostartOp, alloc: std.mem.Allocator) !system_api.Result {
            const io = fs_shared.sharedIo();
            const exe = std.process.executablePathAlloc(io, self.alloc) catch return error.AutostartNotAvailable;
            defer self.alloc.free(exe);
            const path = launch_agent.plistPath(self.alloc, config.app_id) catch return error.AutostartNotAvailable;
            defer self.alloc.free(path);
            switch (op) {
                .query => return try self.autostartResult(alloc, path, exe),
                .enable => |args| {
                    if (std.fs.path.dirname(path)) |dir| self.makeDirPath(dir);
                    const text = launch_agent.renderPlist(self.alloc, config.app_id, exe, args) catch return error.AutostartNotAvailable;
                    defer self.alloc.free(text);
                    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = text }) catch return error.AutostartNotAvailable;
                    log.print("[autostart] enabled: {s}", .{path});
                    return try self.autostartResult(alloc, path, exe);
                },
                .disable => {
                    std.Io.Dir.cwd().deleteFile(io, path) catch {};
                    log.print("[autostart] disabled (removed {s})", .{path});
                    return .{ .state = .{ .enabled = false, .command = null } };
                },
                .toggle => {
                    const cur = try self.autostartResult(alloc, path, exe);
                    if (cur.state.enabled) {
                        std.Io.Dir.cwd().deleteFile(io, path) catch {};
                        log.print("[autostart] toggled off", .{});
                        return .{ .state = .{ .enabled = false, .command = null } };
                    }
                    if (std.fs.path.dirname(path)) |dir| self.makeDirPath(dir);
                    const text = launch_agent.renderPlist(self.alloc, config.app_id, exe, null) catch return error.AutostartNotAvailable;
                    defer self.alloc.free(text);
                    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = text }) catch return error.AutostartNotAvailable;
                    log.print("[autostart] toggled on", .{});
                    return try self.autostartResult(alloc, path, exe);
                },
            }
        }

        fn autostartResult(self: *Self, alloc: std.mem.Allocator, path: []const u8, exe: []const u8) !system_api.Result {
            const io = fs_shared.sharedIo();
            const text = std.Io.Dir.cwd().readFileAlloc(io, path, self.alloc, .limited(64 * 1024)) catch null;
            defer if (text) |t| self.alloc.free(t);
            const st = launch_agent.stateFromText(text, exe);
            if (st.command) |cmd| {
                const cmd_copy = try alloc.dupe(u8, cmd);
                return .{ .state = .{ .enabled = st.enabled, .command = cmd_copy } };
            }
            return .{ .state = .{ .enabled = false, .command = null } };
        }

        /// system_fn：.store / .updater / .info / .cursor_position / .shell
        /// （其余 system_api 面随 v0.5.9+ 对等补，降级为 SystemNotAvailable）。
        // ------------------------------------------------------------------
        // v1.0.1-e：子 WebView（`window.zilt.webviews.*`，与 Windows/Linux 同语义）
        //   create/remove/navigate/setBounds/focus/list/eval/reparent/
        //   setUserAgent/setBrowserAccelerators/cdp(NotSupported)
        // 子 WKWebView 挂在所属窗口主 webview（contentView）之上，坐标对外用
        // 左上原点、内部换算 AppKit 底左原点；窗口尺寸变化时保持贴顶（bottom margin 弹性）。
        // ------------------------------------------------------------------
        fn childById(self: *Self, id: i64) ?*ChildView {
            for (self.children.items) |*c| {
                if (c.id == id) return c;
            }
            return null;
        }

        fn childParentWebview(self: *Self, window_id: u32) ?Id {
            if (window_id == 0) return if (self.window_ready) self.webview else null;
            for (self.wins.items) |it| {
                if (it.id == window_id) return it.webview;
            }
            return null;
        }

        fn windowForChild(self: *Self, window_id: u32) ?Id {
            if (window_id == 0) return if (self.window_ready) self.window else null;
            for (self.wins.items) |it| {
                if (it.id == window_id) return it.win;
            }
            return null;
        }

        fn childCount(self: *Self, window_id: u32) usize {
            var n: usize = 0;
            for (self.children.items) |c| {
                if (c.window_id == window_id) n += 1;
            }
            return n;
        }

        fn childFrame(self: *Self, parent: Id, x: i32, y: i32, w: i32, h: i32) NSRect {
            _ = self;
            const b = boundsOf(parent);
            const fw: f64 = @floatFromInt(if (w < 0) 0 else w);
            const fh: f64 = @floatFromInt(if (h < 0) 0 else h);
            return .{
                .origin = .{
                    .x = @floatFromInt(x),
                    .y = b.size.h - @as(f64, @floatFromInt(@max(y, 0))) - fh,
                },
                .size = .{ .w = fw, .h = fh },
            };
        }

        fn runWebviewsOp(self: *Self, window_id: u32, op: system_api.WebviewsOp, alloc: std.mem.Allocator) !system_api.Result {
            switch (op) {
                .create => |req| {
                    if (req.width <= 0 or req.height <= 0) return error.InvalidWindowSize;
                    const parent = self.childParentWebview(window_id) orelse return error.WindowNotAvailable;
                    const part_name: ?[]u8 = if (req.partition) |raw| blk: {
                        if (raw.len == 0) break :blk null;
                        break :blk (profile.sanitizePartition(self.alloc, raw) catch null);
                    } else null;
                    const wv = self.makeWebView(@intCast(req.width), @intCast(req.height), .{
                        .incognito = req.incognito,
                        .partition = part_name,
                    }) catch {
                        if (part_name) |p| self.alloc.free(p);
                        return error.WebViewNotAvailable;
                    };
                    const id = self.next_child_id_seq;
                    self.next_child_id_seq += 1;
                    const cv = ChildView{
                        .id = id,
                        .window_id = window_id,
                        .webview = wv,
                        .partition = part_name,
                        .user_agent = if (req.user_agent) |ua| (if (ua.len > 0) (self.alloc.dupe(u8, ua) catch null) else null) else null,
                        .browser_accelerators = req.browser_accelerators,
                        .x = req.x,
                        .y = req.y,
                        .width = req.width,
                        .height = req.height,
                    };
                    if (cv.user_agent) |ua| {
                        _ = msg1(void, wv, "setCustomUserAgent:", objc.nsString(ua.ptr, ua.len));
                    }
                    const frame = self.childFrame(parent, req.x, req.y, req.width, req.height);
                    _ = objc.msgSend(*const fn (Id, Sel, NSRect) callconv(.c) void)(wv, objc.sel("setFrame:"), frame);
                    // NSViewMinYMargin (8)：窗口改高宽时保持贴顶（子视图位置由前端 setBounds 管理）
                    _ = objc.msgSend(*const fn (Id, Sel, c_ulong) callconv(.c) void)(wv, objc.sel("setAutoresizingMask:"), 8);
                    _ = msg1(void, parent, "addSubview:", wv);
                    self.children.append(self.alloc, cv) catch return error.OutOfMemory;
                    if (req.url.len > 0) self.loadUrlIn(wv, req.url) catch {};
                    log.print("[webviews] child #{d} created on window #{d} ({d}x{d}@{d},{d}) partition={s}", .{
                        id, window_id, req.width, req.height, req.x, req.y, if (part_name) |p| p else "-",
                    });
                    if (part_name) |p| {
                        const pj = try std.json.Stringify.valueAlloc(alloc, p, .{});
                        defer alloc.free(pj);
                        return .{ .json = try std.fmt.allocPrint(alloc, "{{\"id\":{d},\"partition\":{s},\"queued\":false}}", .{ id, pj }) };
                    }
                    return .{ .json = try std.fmt.allocPrint(alloc, "{{\"id\":{d}}}", .{id}) };
                },
                .remove => |id| {
                    var idx: ?usize = null;
                    for (self.children.items, 0..) |c, i| {
                        if (c.id == id) {
                            idx = i;
                            break;
                        }
                    }
                    const i = idx orelse return .{ .ok = false };
                    const cv = self.children.swapRemove(i);
                    _ = msg0(void, cv.webview, "removeFromSuperview");
                    if (cv.partition) |p| self.alloc.free(p);
                    if (cv.user_agent) |ua| self.alloc.free(ua);
                    log.print("[webviews] child #{d} removed (window #{d})", .{ id, cv.window_id });
                    return .{ .ok = true };
                },
                .navigate => |req| {
                    if (req.url.len == 0) return .{ .ok = false };
                    const cv = self.childById(req.id) orelse return .{ .ok = false };
                    self.loadUrlIn(cv.webview, req.url) catch return .{ .ok = false };
                    log.print("[webviews] child #{d} navigate {s}", .{ req.id, req.url });
                    return .{ .ok = true };
                },
                .set_bounds => |req| {
                    const cv = self.childById(req.id) orelse return .{ .ok = false };
                    const parent = self.childParentWebview(cv.window_id) orelse return .{ .ok = false };
                    cv.x = req.x;
                    cv.y = req.y;
                    cv.width = req.width;
                    cv.height = req.height;
                    const frame = self.childFrame(parent, req.x, req.y, req.width, req.height);
                    _ = objc.msgSend(*const fn (Id, Sel, NSRect) callconv(.c) void)(cv.webview, objc.sel("setFrame:"), frame);
                    return .{ .ok = true };
                },
                .focus => |id| {
                    const cv = self.childById(id) orelse return .{ .ok = false };
                    const win = self.windowForChild(cv.window_id) orelse return .{ .ok = false };
                    _ = msg1(bool, win, "makeFirstResponder:", cv.webview);
                    return .{ .ok = true };
                },
                .list => {
                    // 与 Windows/Linux 对齐：[{id, ready, partition, user_agent, browser_accelerators}]
                    var out: std.ArrayListUnmanaged(u8) = .empty;
                    errdefer out.deinit(alloc);
                    try out.append(alloc, '[');
                    var emitted: usize = 0;
                    for (self.children.items) |cv| {
                        if (cv.window_id != window_id) continue;
                        if (emitted != 0) try out.append(alloc, ',');
                        emitted += 1;
                        const pj = if (cv.partition) |p|
                            try std.json.Stringify.valueAlloc(alloc, p, .{})
                        else
                            try alloc.dupe(u8, "null");
                        defer alloc.free(pj);
                        const uaj = if (cv.user_agent) |ua|
                            try std.json.Stringify.valueAlloc(alloc, ua, .{})
                        else
                            try alloc.dupe(u8, "null");
                        defer alloc.free(uaj);
                        const chunk = try std.fmt.allocPrint(
                            alloc,
                            "{{\"id\":{d},\"window_id\":{d},\"ready\":true,\"partition\":{s},\"user_agent\":{s},\"browser_accelerators\":{s}}}",
                            .{ cv.id, cv.window_id, pj, uaj, boolStr(cv.browser_accelerators) },
                        );
                        defer alloc.free(chunk);
                        try out.appendSlice(alloc, chunk);
                    }
                    try out.append(alloc, ']');
                    return .{ .json = try out.toOwnedSlice(alloc) };
                },
                .eval => |req| {
                    const cv = self.childById(req.id) orelse return .{ .ok = false };
                    const script_json = try std.json.Stringify.valueAlloc(alloc, req.script, .{});
                    defer alloc.free(script_json);
                    const wrapper = try std.fmt.allocPrint(
                        alloc,
                        \\(function() {{
                        \\  var id = {d}, rid = {d};
                        \\  function post(ok, v) {{
                        \\    try {{
                        \\      var payload = ok
                        \\        ? {{id:id, rid:rid, ok:true, result: JSON.stringify(v === undefined ? null : v)}}
                        \\        : {{id:id, rid:rid, ok:false, error: String((v && v.message) || v)}};
                        \\      window.webkit.messageHandlers.zilt.postMessage({{zilt:1, kind:"event", name:"__zilt.macosChildEvalResult", payload:payload}});
                        \\    }} catch (e) {{}}
                        \\  }}
                        \\  Promise.resolve().then(function() {{ return (0, eval)({s}); }}).then(
                        \\    function(v) {{ post(true, v); }},
                        \\    function(e) {{ post(false, e); }}
                        \\  );
                        \\}})();
                        ,
                        .{ cv.id, req.rid, script_json },
                    );
                    defer alloc.free(wrapper);
                    _ = objc.msgSend(*const fn (Id, Sel, Id, ?*const anyopaque) callconv(.c) void)(
                        cv.webview, objc.sel("evaluateJavaScript:completionHandler:"), objc.nsString(wrapper.ptr, wrapper.len), null,
                    );
                    return .{ .json = try std.fmt.allocPrint(alloc, "{{\"pending\":true,\"rid\":{d}}}", .{req.rid}) };
                },
                .reparent => |req| {
                    const target_id: u32 = if (req.window_id == 0) 0 else req.window_id;
                    const target_parent = self.childParentWebview(target_id) orelse return .{ .ok = false };
                    const cv = self.childById(req.id) orelse return .{ .ok = false };
                    if (cv.window_id == target_id) return .{ .ok = true };
                    _ = msg0(void, cv.webview, "removeFromSuperview");
                    cv.window_id = target_id;
                    const frame = self.childFrame(target_parent, cv.x, cv.y, cv.width, cv.height);
                    _ = objc.msgSend(*const fn (Id, Sel, NSRect) callconv(.c) void)(cv.webview, objc.sel("setFrame:"), frame);
                    _ = msg1(void, target_parent, "addSubview:", cv.webview);
                    log.print("[webviews] child #{d} reparented window #{d} -> #{d}", .{ req.id, window_id, target_id });
                    return .{ .ok = true };
                },
                .set_user_agent => |req| {
                    const cv = self.childById(req.id) orelse return .{ .ok = false };
                    const new_ua: ?[]u8 = if (req.user_agent.len == 0)
                        null
                    else
                        (self.alloc.dupe(u8, req.user_agent) catch return error.OutOfMemory);
                    if (req.user_agent.len == 0) {
                        _ = msg1(void, cv.webview, "setCustomUserAgent:", @as(?Id, null));
                    } else {
                        _ = msg1(void, cv.webview, "setCustomUserAgent:", objc.nsString(req.user_agent.ptr, req.user_agent.len));
                    }
                    if (cv.user_agent) |old| self.alloc.free(old);
                    cv.user_agent = new_ua;
                    return .{ .ok = true };
                },
                // WKWebView 无浏览器加速键开关 API → 与 Linux 同：仅记录并如实上报
                .set_browser_accelerators => |req| {
                    const cv = self.childById(req.id) orelse return .{ .ok = false };
                    cv.browser_accelerators = req.enabled;
                    log.print("[webviews] child #{d} browser accelerators={s} recorded (WKWebView has no equivalent API)", .{ req.id, boolStr(req.enabled) });
                    return .{ .ok = true };
                },
                // WKWebView 无 CDP 通道 → 与 Linux 同返回 NotSupported
                .cdp => return error.NotSupported,
            }
        }

        fn systemEntry(backend_ptr: *anyopaque, window_id: u32, alloc: std.mem.Allocator, req: system_api.Request) anyerror!system_api.Result {
            const self: *Self = @ptrCast(@alignCast(backend_ptr));
            switch (req) {
                // v1.0.1-e：子 WebView（webviews.*）
                .webviews => |op| return self.runWebviewsOp(window_id, op, alloc),
                // v1.0.1-d：开机自启（LaunchAgent plist：~/Library/LaunchAgents/<app_id>.plist）
                .autostart => |op| return self.runAutostartOp(op, alloc),
                .store => |op| return self.runStoreOp(op, alloc),
                .updater => |op| return self.runUpdaterOp(op, alloc),
                .info => |kind| return .{ .json = try self.collectSystemInfo(kind, alloc, window_id) },
                // AppKit 光标原点在左下 → 对外语义（左上原点）
                .cursor_position => {
                    const p = structMsg(Pt, objc.cls("NSEvent"), "mouseLocation");
                    return .{ .json = try std.fmt.allocPrint(alloc, "{{\"x\":{d},\"y\":{d}}}", .{
                        toI32(p.x), macos_sysinfo.flipY(screenHeight(), p.y, 0),
                    }) };
                },
                .shell => |target| {
                    try self.openShellTarget(target);
                    return .{ .ok = true };
                },
                // v0.10.4：运行时授权（list / grant / revoke），落盘 acl.json
                .acl => |op| {
                    self.ensureAcl();
                    return self.acl.runOp(op, alloc);
                },
                // v0.10.4：受限文件访问（桌面 scope 全集；非私有 scope 由 ACL 把关）
                // v0.10.6：watch/unwatch 走 kqueue 监视器（其余 op 仍由 fs_shared 统一实现）
                .fs => |op| switch (op) {
                    .watch => |wreq| return self.startFsWatch(window_id, wreq, alloc),
                    .unwatch => |id| return self.stopFsWatch(id),
                    else => return fs_shared.runOp(self.fsEnv(), op, alloc),
                },
                // v0.10.5：HTTP（std.http.Client + 后台线程 + httpResponse/httpChunk 事件）
                .http => |op| return self.runHttpOp(op),
                // v0.10.6：SQL（系统自带 libsqlite3 动态加载；与 Linux 同一份 sqlite_ffi）
                .sql => |op| return self.runSqlOp(op, alloc),
                // v0.10.6：WebSocket（std.http.Client 的 TLS 流 + ws.zig 协议层）
                .ws => |op| switch (op) {
                    .connect => |c| return self.startWs(window_id, c, alloc),
                    .send => |s| return self.wsSend(s),
                    .close => |c| return self.wsClose(c),
                },
                else => return error.SystemNotAvailable,
            }
        }

        // ------------------------------------------------------------------
        // v0.10.6：WebSocket（std.http.Client 的 TLS 流 + ws.zig 协议层）
        //
        // 事件与 Linux 对齐：`wsEvent {id, kind, data, binary, err}`，
        // kind = open / message / close / error。连接与收发在两次线程里跑
        // （reader 阻塞读帧、writer 消费发送队列），事件经 deliverAsync 封送。
        const WsCtx = struct {
            backend: *Self,
            window_id: u32,
        };

        fn wsJsonStr(alloc: std.mem.Allocator, in: []const u8) ?[]u8 {
            return std.json.Stringify.valueAlloc(alloc, in, .{}) catch null;
        }

        fn onWsEvent(ctx: ?*anyopaque, id: i64, ev: ws_std.Event) void {
            const wc: *WsCtx = @ptrCast(@alignCast(ctx orelse return));
            const b = wc.backend;
            const kind: []const u8 = switch (ev.kind) {
                .open => "open",
                .message => "message",
                .close => "close",
                .failure => "error",
            };
            const data_json = wsJsonStr(b.alloc, ev.data) orelse return;
            defer b.alloc.free(data_json);
            const err_json = if (ev.err) |e| (wsJsonStr(b.alloc, e) orelse return) else b.alloc.dupe(u8, "null") catch return;
            defer b.alloc.free(err_json);
            const payload = std.fmt.allocPrint(
                b.alloc,
                "{{\"id\":{d},\"kind\":\"{s}\",\"data\":{s},\"binary\":{},\"code\":{d},\"err\":{s}}}",
                .{ id, kind, data_json, ev.binary, ev.code, err_json },
            ) catch return;
            defer b.alloc.free(payload);
            const msg = ipc.encodeEvent(b.alloc, "wsEvent", payload) catch return;
            defer b.alloc.free(msg);
            b.deliverAsync(wc.window_id, msg);

            // 结束态：交给主线程 join+释放（reader 线程不能自 join）
            if (ev.kind == .close or ev.kind == .failure) b.queueWsFree(ctx);
        }

        fn queueWsFree(self: *Self, raw_ctx: ?*anyopaque) void {
            // ctx 与连接一一对应，用 ctx 反查连接（ctx 由 startWs 分配，连接释放时一并释放）
            const wc: *WsCtx = @ptrCast(@alignCast(raw_ctx orelse return));
            lockSpin(&self.ws_free_mutex);
            defer self.ws_free_mutex.unlock();
            var i: usize = 0;
            while (i < self.ws_conns.items.len) : (i += 1) {
                const c = self.ws_conns.items[i];
                if (c.hooks.ctx != @as(?*anyopaque, @ptrCast(wc))) continue;
                _ = self.ws_conns.swapRemove(i);
                self.ws_pending_free.append(self.alloc, c) catch self.alloc.destroy(c);
                return;
            }
        }

        /// 主线程：join 已结束的连接并释放（drain 每轮调用，幂等）。
        fn reapWs(self: *Self) void {
            if (self.ws_pending_free.items.len == 0) return;
            lockSpin(&self.ws_free_mutex);
            var list: std.ArrayListUnmanaged(*ws_std.Conn) = .empty;
            list.appendSlice(self.alloc, self.ws_pending_free.items) catch {
                self.ws_free_mutex.unlock();
                return;
            };
            self.ws_pending_free.clearRetainingCapacity();
            self.ws_free_mutex.unlock();

            for (list.items) |c| {
                const ctx: ?*WsCtx = if (c.hooks.ctx) |p| @ptrCast(@alignCast(p)) else null;
                ws_std.destroy(c);
                if (ctx) |wc| self.alloc.destroy(wc);
            }
            list.deinit(self.alloc);
        }

        fn startWs(self: *Self, window_id: u32, req: @FieldType(system_api.WsOp, "connect"), alloc: std.mem.Allocator) !system_api.Result {
            _ = alloc;
            if (!self.aclAllowed("http", req.url)) {
                log.print("[ws] denied: {s}", .{req.url});
                return error.PermissionDenied;
            }
            const id = if (req.id != 0) req.id else blk: {
                const v = self.next_ws_id_seq;
                self.next_ws_id_seq += 1;
                break :blk v;
            };
            const wc = try self.alloc.create(WsCtx);
            wc.* = .{ .backend = self, .window_id = window_id };
            const conn = ws_std.start(self.alloc, .{
                .id = id,
                .url = req.url,
                .headers = req.headers,
                .insecure_tls = req.insecure_tls,
            }, .{ .ctx = @ptrCast(wc), .on_event = onWsEvent }) catch |err| {
                self.alloc.destroy(wc);
                log.print("[ws] start failed: {s}", .{@errorName(err)});
                return switch (err) {
                    error.InsecureTlsUnsupported => error.InsecureTlsUnsupported,
                    error.InvalidUrl => error.InvalidUrl,
                    else => error.WsUnavailable,
                };
            };
            try self.ws_conns.append(self.alloc, conn);
            log.print("[ws] connect id={d} {s}", .{ id, req.url });
            return .{ .json = try std.fmt.allocPrint(self.alloc, "{{\"id\":{d}}}", .{id}) };
        }

        fn findWs(self: *Self, id: i64) ?*ws_std.Conn {
            for (self.ws_conns.items) |c| {
                if (c.id == id) return c;
            }
            return null;
        }

        fn wsSend(self: *Self, req: @FieldType(system_api.WsOp, "send")) !system_api.Result {
            const c = self.findWs(req.id) orelse return error.WsNotFound;
            if (!ws_std.send(c, req.data, false)) return error.WsSendFailed;
            return .{ .ok = true };
        }

        fn wsClose(self: *Self, req: @FieldType(system_api.WsOp, "close")) !system_api.Result {
            const c = self.findWs(req.id) orelse return error.WsNotFound;
            ws_std.close(c, req.code, req.reason);
            return .{ .ok = true };
        }

        // ------------------------------------------------------------------
        // v0.10.6：fs.watch / unwatch（kqueue + 目录 diff）
        //
        // 语义与 Linux inotify 对齐：`fsEvent {id, action, path}`（action =
        // added/modified/removed/renamed_old/renamed_new）；v1.0.1-d 起同一次
        // 重扫内按 inode 把 delete+create 配对为 rename（见 fs_watch.zig）。
        // 事件在监视线程触发，经 deliverAsync 封送到主线程（同 http 的做法，
        // 不走 emitWindowEvent：它会转发插件宿主，非线程安全）。
        const FsWatchCtx = struct {
            backend: *Self,
            window_id: u32,
        };

        fn onFsWatchEvent(ctx: ?*anyopaque, id: i64, action: []const u8, path: []const u8) void {
            const c: *FsWatchCtx = @ptrCast(@alignCast(ctx orelse return));
            const payload = std.fmt.allocPrint(
                c.backend.alloc,
                "{{\"id\":{d},\"action\":\"{s}\",\"path\":\"{s}\"}}",
                .{ id, action, path },
            ) catch return;
            defer c.backend.alloc.free(payload);
            const msg = ipc.encodeEvent(c.backend.alloc, "fsEvent", payload) catch return;
            defer c.backend.alloc.free(msg);
            c.backend.deliverAsync(c.window_id, msg);
        }

        fn startFsWatch(self: *Self, window_id: u32, wreq: system_api.FsWatchReq, alloc: std.mem.Allocator) !system_api.Result {
            const fsenv = self.fsEnv();
            const scope = fs_shared.scopeOf(wreq.scope) catch return error.InvalidScope;
            if (!fs_shared.allowed(fsenv, scope, wreq.path, alloc)) return error.PermissionDenied;
            const root = fsRoot(@ptrCast(self), alloc, scope) orelse return error.ScopeUnavailable;
            defer alloc.free(root);
            const dir = if (wreq.path.len == 0 or std.mem.eql(u8, wreq.path, "."))
                try alloc.dupe(u8, root)
            else
                try fs_shared.fs_api.joinChecked(alloc, root, wreq.path);
            defer alloc.free(dir);

            const ctx = try self.alloc.create(FsWatchCtx);
            ctx.* = .{ .backend = self, .window_id = window_id };

            const id = self.next_fs_watch_id;
            const w = fs_watch_mod.start(self.alloc, id, dir, wreq.recursive, onFsWatchEvent, ctx) catch |err| {
                self.alloc.destroy(ctx);
                log.print("[fs] watch failed: {s} ({s})", .{ @errorName(err), dir });
                return switch (err) {
                    error.FileNotFound => error.FileNotFound,
                    else => error.WatchFailed,
                };
            };
            self.next_fs_watch_id += 1;
            try self.fs_watches.append(self.alloc, w);
            log.print("[fs] watch #{d} {s} recursive={}", .{ id, dir, wreq.recursive });
            return .{ .json = try std.fmt.allocPrint(alloc, "{{\"id\":{d}}}", .{id}) };
        }

        fn stopFsWatch(self: *Self, id: i64) !system_api.Result {
            for (self.fs_watches.items, 0..) |w, i| {
                if (w.id != id) continue;
                _ = self.fs_watches.swapRemove(i);
                if (w.ctx) |c| self.alloc.destroy(@as(*FsWatchCtx, @ptrCast(@alignCast(c))));
                fs_watch_mod.stop(w);
                return .{ .ok = true };
            }
            return .{ .ok = false };
        }

        // ------------------------------------------------------------------
        // v0.10.6：SQL（系统自带 libsqlite3）
        //
        // 与 Linux 共用 `src/zilt/sqlite_ffi.zig`（dlopen 候选名按平台切换）：
        // macOS 自带 `/usr/lib/libsqlite3.dylib`，无任何外部依赖。
        // 语义与 Linux / Windows 一致：query → 行集 JSON、execute → {changes,last_id}、
        // migrate → 事务化到目标版本；库缺失时返回 SqliteFailed（不静默降级）。
        fn runSqlOp(_: *Self, op: system_api.SqlOp, alloc: std.mem.Allocator) !system_api.Result {
            {
                const sql_drivers = @import("../../sql_drivers.zig");
                if (sql_drivers.engineOf(op) != .sqlite) return sql_drivers.runSqlNetworkOp(op, alloc);
            }
            if (op == .migrate) {
                const m = op.migrate;
                mac_sqlite.migrate(alloc, m.db, m.statements, m.version) catch |e| {
                    log.print("[sql] migrate failed: {s} (db={s})", .{ @errorName(e), m.db });
                    return error.SqliteFailed;
                };
                log.print("[sql] migrated to v{d} ({d} statements)", .{ m.version, m.statements.len });
                return .{ .ok = true };
            }
            const q = switch (op) {
                .query => |x| x,
                .execute => |x| x,
                .migrate => unreachable,
            };
            const want_rows = op == .query;
            const out = mac_sqlite.run(alloc, q.db, q.sql, q.params, want_rows) catch |e| {
                log.print("[sql] {s} failed: {s} (db={s})", .{ @tagName(op), @errorName(e), q.db });
                return error.SqliteFailed;
            };
            return .{ .json = out };
        }

        // ------------------------------------------------------------------
        // v0.10.5：HTTP（std.http.Client）
        //
        // 传输选型见 docs/ZILT.md §6.6（方案 C：桌面用
        // `std.http.Client`，移动端走系统信任链）。请求构造与事件载荷走
        // `http_shared`，与 Linux / Windows 逐字段同形；传输、TLS、代理是平台语义。
        //
        // 已知边界（刻意不做假实现，也不静默降级）：
        //   * `insecure_tls` **不支持** → 明确返回 `InsecureTlsUnsupported`。
        //     `std.http.Client` 没有跳过证书校验的公开开关；静默忽略会把
        //     「不校验」变成「校验」，自签测试环境会以难排查的方式失败。
        //   * `timeout_ms` **未强制**：`std.http.Client` 只在连接阶段有超时且
        //     公开 API 不暴露；整请求超时需自建 watchdog，本切片不做。
        //   * 代理：只认显式 `req.proxy` 与 `*_proxy` 环境变量；**不读 macOS
        //     系统代理设置**（SCDynamicStore / PAC）——企业环境需显式传 proxy。
        //   * `upload_resumable` 不做（阶段 1）→ `UploadResumableNotAvailable`。
        //   * CA：`std.http.Client` 在 `now == null` 时自动 rescan 系统钥匙串
        //     （SystemRootCertificates + System.keychain），故 MDM 装到 System
        //     keychain 的企业根证书**可用**；仅装在 login keychain 的用户证书不可用。
        // ------------------------------------------------------------------

        fn runHttpOp(self: *Self, op: system_api.HttpOp) !system_api.Result {
            const req = switch (op) {
                .request => |r| r,
                .upload_resumable => return error.UploadResumableNotAvailable,
            };
            // v0.1.21 对齐：http scope 走 ACL（含 URL 形式资源）
            if (!self.aclAllowed("http", req.url)) {
                log.print("[http] denied: {s}", .{req.url});
                return error.PermissionDenied;
            }
            return self.httpRequestStart(req);
        }

        /// v0.10.5：HTTP 冒烟探针。未设 `ZILT_HTTP_PROBE_URL` 时什么都不做（普通冒烟
        /// 与生产构建都不发网络请求）。固定 id 便于在 `emitHttpResponse` 里识别。
        fn startHttpProbe(self: *Self) void {
            const raw = std.c.getenv("ZILT_HTTP_PROBE_URL") orelse return;
            const url = std.mem.span(raw);
            if (url.len == 0) return;
            const id: i64 = 0x5A17_0001;
            self.http_probe_id = id;
            _ = self.runHttpOp(.{ .request = .{
                .id = id,
                .url = url,
                .method = "GET",
                .timeout_ms = 8_000,
            } }) catch |err| {
                log.print("[macos] http ok=false err={s}", .{@errorName(err)});
                self.http_probe_ok.store(false, .seq_cst);
                self.http_probe_done.store(true, .seq_cst);
                return;
            };
            log.print("[macos] http probe dispatched url={s}", .{url});
        }

        const HttpJob = struct {
            backend: *Self,
            id: i64,
            url: []u8,
            method: []u8,
            headers: []u8,
            body: []u8,
            multipart: ?[]system_api.MultiPart,
            proxy: ?[]u8,
            insecure_tls: bool,
            follow_redirects: bool,
            stream: bool,
            upload_progress: bool,

            fn deinit(self: *HttpJob, a: std.mem.Allocator) void {
                a.free(self.url);
                a.free(self.method);
                a.free(self.headers);
                a.free(self.body);
                if (self.proxy) |p| a.free(p);
                if (self.multipart) |parts| {
                    for (parts) |p| freePart(a, p);
                    a.free(parts);
                }
                a.destroy(self);
            }
        };

        fn freePart(a: std.mem.Allocator, p: system_api.MultiPart) void {
            a.free(p.name);
            a.free(p.data);
            if (p.filename) |f| a.free(f);
            if (p.content_type) |c| a.free(c);
            a.free(p.encoding);
        }

        fn dupPart(a: std.mem.Allocator, src: system_api.MultiPart) !system_api.MultiPart {
            const name = try a.dupe(u8, src.name);
            errdefer a.free(name);
            const data = try a.dupe(u8, src.data);
            errdefer a.free(data);
            const filename = if (src.filename) |f| try a.dupe(u8, f) else null;
            errdefer if (filename) |f| a.free(f);
            const content_type = if (src.content_type) |c| try a.dupe(u8, c) else null;
            errdefer if (content_type) |c| a.free(c);
            const encoding = try a.dupe(u8, src.encoding);
            return .{ .name = name, .data = data, .filename = filename, .content_type = content_type, .encoding = encoding };
        }

        fn dupParts(a: std.mem.Allocator, parts: []const system_api.MultiPart) ![]system_api.MultiPart {
            const out = try a.alloc(system_api.MultiPart, parts.len);
            var filled: usize = 0;
            for (parts) |src| {
                const p = dupPart(a, src) catch |err| {
                    for (out[0..filled]) |q| freePart(a, q);
                    a.free(out);
                    return err;
                };
                out[filled] = p;
                filled += 1;
            }
            return out;
        }

        /// 派发：把所有字段深拷贝到 page_allocator（worker 线程持有所有权；
        /// dispatch 的 per-message arena 会在消息处理结束时回收，不能跨线程借用）。
        fn httpRequestStart(self: *Self, req: system_api.HttpRequest) !system_api.Result {
            const a = std.heap.page_allocator;
            const id = if (req.id != 0) req.id else blk: {
                const v = self.next_http_id_seq;
                self.next_http_id_seq += 1;
                break :blk v;
            };

            const job = a.create(HttpJob) catch return error.OutOfMemory;
            errdefer a.destroy(job);
            const url = try a.dupe(u8, req.url);
            errdefer a.free(url);
            const method = try a.dupe(u8, req.method);
            errdefer a.free(method);
            const headers = try a.dupe(u8, req.headers);
            errdefer a.free(headers);
            const body = try a.dupe(u8, req.body);
            errdefer a.free(body);
            const proxy = if (req.proxy) |p| try a.dupe(u8, p) else null;
            errdefer if (proxy) |p| a.free(p);
            var multipart: ?[]system_api.MultiPart = null;
            errdefer if (multipart) |parts| {
                for (parts) |p| freePart(a, p);
                a.free(parts);
            };
            if (req.multipart) |parts| multipart = try dupParts(a, parts);

            job.* = .{
                .backend = self,
                .id = id,
                .url = url,
                .method = method,
                .headers = headers,
                .body = body,
                .multipart = multipart,
                .proxy = proxy,
                .insecure_tls = req.insecure_tls,
                .follow_redirects = req.follow_redirects,
                .stream = req.stream,
                .upload_progress = req.upload_progress,
            };

            const t = std.Thread.spawn(.{ .stack_size = 512 * 1024 }, httpWorker, .{job}) catch {
                job.deinit(a);
                return error.HttpSpawnFailed;
            };
            t.detach();
            return .{ .ok = true };
        }

        // ---- 事件（worker 线程安全：deliverAsync 走队列 + 主线程封送）----

        fn emitHttpEvent(self: *Self, name: []const u8, payload: []const u8) void {
            const msg = ipc.encodeEvent(self.alloc, name, payload) catch return;
            defer self.alloc.free(msg);
            // 不用 emitWindowEvent：它会把事件转发给插件宿主，而插件宿主不是
            // 线程安全的（Linux 的 emitRawToWindow 同样不做插件转发）。
            self.deliverAsync(0, msg);
        }

        fn emitHttpResponse(self: *Self, id: i64, status: u16, body: []const u8, err: ?[]const u8) void {
            const p = http_shared.responsePayload(self.alloc, id, status, body, err) catch return;
            defer self.alloc.free(p);
            self.emitHttpEvent("httpResponse", p);

            // 冒烟探针（CI 硬断言 `[macos] http ok=true status=200`）
            if (self.http_probe_id != 0 and id == self.http_probe_id) {
                const ok = err == null and status >= 200 and status < 400;
                if (err) |e| {
                    log.print("[macos] http ok=false err={s}", .{e});
                } else {
                    log.print("[macos] http ok={s} status={d} len={d}", .{ boolStr(ok), status, body.len });
                }
                self.http_probe_ok.store(ok, .seq_cst);
                self.http_probe_done.store(true, .seq_cst);
            }
        }

        fn emitHttpProgress(self: *Self, id: i64, written: u64, total: u64) void {
            const p = http_shared.progressPayload(self.alloc, id, written, total) catch return;
            defer self.alloc.free(p);
            self.emitHttpEvent("httpUploadProgress", p);
        }

        // ---- 流式响应：自定义 Writer，边收边发 httpChunk（base64）----

        const ChunkSink = struct {
            writer: std.Io.Writer,
            backend: *Self,
            id: i64,
            seq: u64 = 0,
            buf: [4096]u8 = undefined,

            fn drain(w: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
                const s: *ChunkSink = @alignCast(@fieldParentPtr("writer", w));
                if (w.end > 0) {
                    s.emit(w.buffer[0..w.end]);
                    w.end = 0;
                }
                const slice = data[0 .. data.len - 1];
                const pattern = data[slice.len];
                var written: usize = 0;
                for (slice) |bytes| {
                    s.emit(bytes);
                    written += bytes.len;
                }
                var i: usize = 0;
                while (i < splat) : (i += 1) {
                    s.emit(pattern);
                    written += pattern.len;
                }
                return written;
            }

            fn sendFile(_: *std.Io.Writer, _: *std.Io.File.Reader, _: std.Io.Limit) std.Io.Writer.FileError!usize {
                return error.Unimplemented;
            }

            fn emit(s: *ChunkSink, bytes: []const u8) void {
                if (bytes.len == 0) return;
                const p = http_shared.chunkPayload(s.backend.alloc, s.id, s.seq, bytes) catch return;
                defer s.backend.alloc.free(p);
                s.seq += 1;
                s.backend.emitHttpEvent("httpChunk", p);
            }
        };

        fn httpMethod(name: []const u8) ?std.http.Method {
            inline for (@typeInfo(std.http.Method).@"enum".field_names) |field| {
                if (std.ascii.eqlIgnoreCase(name, field)) return @field(std.http.Method, field);
            }
            return null;
        }

        /// std 的 `Request` 在 safety 构建下断言头不含 `:`（name）与 CR/LF（name/value）；
        /// 非法头直接跳过，而不是让整个请求 panic。
        fn headerSafe(h: http_shared.Header) bool {
            if (h.name.len == 0) return false;
            if (std.mem.indexOfScalar(u8, h.name, ':') != null) return false;
            if (std.mem.findAny(u8, h.name, "\r\n") != null) return false;
            if (std.mem.findAny(u8, h.value, "\r\n") != null) return false;
            return true;
        }

        fn envAny(names: []const [:0]const u8) ?[]const u8 {
            for (names) |n| {
                const v = std.c.getenv(n.ptr) orelse continue;
                const s = std.mem.span(v);
                if (s.len > 0) return s;
            }
            return null;
        }

        fn makeProxy(a: std.mem.Allocator, raw: []const u8) ?*std.http.Client.Proxy {
            const u = net.parseUrl(raw) catch return null;
            // IPv6 字面量（`[::1]`）过不了 HostName 校验 → 放弃代理（不猜）
            const host = std.Io.net.HostName.init(u.host) catch return null;
            const px = a.create(std.http.Client.Proxy) catch return null;
            px.* = .{
                .protocol = if (u.secure) .tls else .plain,
                .host = host,
                .authorization = null,
                .port = u.port,
                .supports_connect = true,
            };
            return px;
        }

        fn httpWorker(job: *HttpJob) void {
            const self = job.backend;
            const a = std.heap.page_allocator;
            defer job.deinit(a);
            var threaded: std.Io.Threaded = .init(a, .{});
            defer threaded.deinit();
            const io = threaded.io();

            if (job.insecure_tls) {
                self.emitHttpResponse(job.id, 0, "", "InsecureTlsUnsupported");
                return;
            }
            const method = httpMethod(job.method) orelse {
                self.emitHttpResponse(job.id, 0, "", "UnsupportedMethod");
                return;
            };

            const headers = http_shared.parseHeaders(a, job.headers) catch {
                self.emitHttpResponse(job.id, 0, "", "OutOfMemory");
                return;
            };
            defer a.free(headers);

            // multipart 覆盖 body 并自动设置 Content-Type（与 Linux/Windows 同语义）
            const req_view: system_api.HttpRequest = .{
                .id = job.id,
                .url = job.url,
                .method = job.method,
                .headers = job.headers,
                .body = job.body,
                .multipart = job.multipart,
            };
            var body = http_shared.buildBody(a, req_view) catch {
                self.emitHttpResponse(job.id, 0, "", "OutOfMemory");
                return;
            };
            defer body.deinit(a);

            var extra: std.ArrayListUnmanaged(std.http.Header) = .empty;
            defer extra.deinit(a);
            for (headers) |h| {
                // multipart 的 Content-Type 覆盖用户头
                if (body.content_type != null and std.ascii.eqlIgnoreCase(h.name, "content-type")) continue;
                if (!headerSafe(h)) continue;
                extra.append(a, .{ .name = h.name, .value = h.value }) catch {
                    self.emitHttpResponse(job.id, 0, "", "OutOfMemory");
                    return;
                };
            }
            if (body.content_type) |ct| {
                extra.append(a, .{ .name = "Content-Type", .value = ct }) catch {
                    self.emitHttpResponse(job.id, 0, "", "OutOfMemory");
                    return;
                };
            }

            // 代理：显式 req.proxy 优先，否则 `*_proxy` 环境变量（与
            // std.http.Client.initDefaultProxies 同变量名）；不读 macOS 系统代理设置。
            var proxy_plain: ?*std.http.Client.Proxy = null;
            var proxy_tls: ?*std.http.Client.Proxy = null;
            defer {
                if (proxy_plain) |p| a.destroy(p);
                if (proxy_tls) |p| a.destroy(p);
            }
            const plain_raw = job.proxy orelse envAny(&.{ "http_proxy", "HTTP_PROXY", "all_proxy", "ALL_PROXY" });
            const tls_raw = job.proxy orelse envAny(&.{ "https_proxy", "HTTPS_PROXY", "all_proxy", "ALL_PROXY" });
            if (plain_raw) |raw| proxy_plain = makeProxy(a, raw);
            if (tls_raw) |raw| proxy_tls = makeProxy(a, raw);

            var client: std.http.Client = .{ .allocator = a, .io = io };
            defer client.deinit();
            client.http_proxy = proxy_plain;
            client.https_proxy = proxy_tls;

            // 上传进度：粗粒度（发送前 0/total、完成时 total/total）——std.http.Client
            // 的 fetch 是整块 payload 写入，无字节级回调（与 Linux libsoup3 同限制）。
            if (job.upload_progress) self.emitHttpProgress(job.id, 0, body.data.len);

            const redirect_behavior: std.http.Client.Request.RedirectBehavior =
                if (job.follow_redirects) .init(10) else .unhandled;

            var sink: ChunkSink = .{ .backend = self, .id = job.id, .writer = undefined };
            sink.writer = .{
                .vtable = &.{ .drain = ChunkSink.drain, .sendFile = ChunkSink.sendFile },
                .buffer = &sink.buf,
            };
            var aw: std.Io.Writer.Allocating = .init(a);
            defer aw.deinit();

            const result = client.fetch(.{
                .location = .{ .url = job.url },
                .method = method,
                .payload = if (body.data.len > 0) body.data else null,
                .extra_headers = extra.items,
                .redirect_behavior = redirect_behavior,
                .response_writer = if (job.stream) &sink.writer else &aw.writer,
            }) catch |err| {
                self.emitHttpResponse(job.id, 0, "", @errorName(err));
                return;
            };

            if (job.upload_progress) self.emitHttpProgress(job.id, body.data.len, body.data.len);

            const status: u16 = @intFromEnum(result.status);
            if (job.stream) {
                // 流式：body 已在 httpChunk 里发完，httpResponse 的 body 为空
                self.emitHttpResponse(job.id, status, "", null);
            } else {
                const bytes = aw.toOwnedSlice() catch {
                    self.emitHttpResponse(job.id, status, "", "OutOfMemory");
                    return;
                };
                defer a.free(bytes);
                self.emitHttpResponse(job.id, status, bytes, null);
            }
        }

        /// 冒烟探针：store set/get/remove 往返（CI 硬断言 [macos] store ok=true）。
        fn runStoreProbe(self: *Self) bool {
            const alloc = self.alloc;
            _ = self.runStoreOp(.{ .set = .{ .key = "zilt-smoke", .value = "macos-store" } }, alloc) catch {
                log.print("[macos] store ok=false", .{});
                return false;
            };
            const get_res = self.runStoreOp(.{ .get = "zilt-smoke" }, alloc) catch {
                log.print("[macos] store ok=false", .{});
                return false;
            };
            var ok = false;
            if (get_res == .json) {
                ok = std.mem.eql(u8, get_res.json, "\"macos-store\"");
                alloc.free(get_res.json);
            }
            _ = self.runStoreOp(.{ .remove = "zilt-smoke" }, alloc) catch {};
            log.print("[macos] store ok={s}", .{boolStr(ok)});
            return ok;
        }

        // ------------------------------------------------------------------
        // v0.5.8：系统信息（sysctl + NSScreen + IOKit）/ Shell / 系统事件观察者
        // ------------------------------------------------------------------

        /// NSProcessInfo operatingSystemVersion（24 字节 struct → x86_64 走 stret）
        const OsVersionRaw = extern struct { major: c_long, minor: c_long, patch: c_long };

        fn collectSystemInfo(self: *Self, kind: system_api.InfoKind, alloc: std.mem.Allocator, window_id: u32) ![]u8 {
            switch (kind) {
                .os => {
                    const info = try self.collectOsInfo(alloc);
                    defer macos_sysinfo.freeOsInfo(alloc, &info);
                    return sysinfo_mod.osToJson(alloc, info);
                },
                .monitors => {
                    const monitors = try self.collectMonitors(alloc, window_id);
                    defer alloc.free(monitors);
                    return sysinfo_mod.monitorsToJson(alloc, monitors);
                },
                .all => {
                    const info = try self.collectOsInfo(alloc);
                    defer macos_sysinfo.freeOsInfo(alloc, &info);
                    const os_json = try sysinfo_mod.osToJson(alloc, info);
                    defer alloc.free(os_json);
                    const monitors = try self.collectMonitors(alloc, window_id);
                    defer alloc.free(monitors);
                    const mons_json = try sysinfo_mod.monitorsToJson(alloc, monitors);
                    defer alloc.free(mons_json);
                    return std.fmt.allocPrint(alloc, "{{\"os\":{s},\"monitors\":{s}}}", .{ os_json, mons_json });
                },
                .gpu => {
                    const gpus = try self.collectGpus(alloc);
                    defer {
                        for (gpus) |g| macos_sysinfo.freeGpu(alloc, g);
                        alloc.free(gpus);
                    }
                    return sysinfo_mod.gpuToJson(alloc, gpus);
                },
            }
        }

        /// 版本取 kern.osproductversion（不经 10.16 兼容层压平）；没有该 sysctl 的旧系统
        /// 退回 NSProcessInfo + 内核主版本反推。build 恒 0：macOS 构建号是字母数字串（25B2083）。
        fn collectOsInfo(self: *Self, alloc: std.mem.Allocator) !sysinfo_mod.OsInfo {
            var v: macos_sysinfo.Version = .{ .major = 10, .minor = 16 };
            var known = false;
            var buf: [64]u8 = undefined;
            if (sysctlString("kern.osproductversion", &buf)) |product| {
                if (macos_sysinfo.parseDotted(product)) |parsed| {
                    v = parsed;
                    known = true;
                }
            }
            if (!known) {
                const raw = structMsg(OsVersionRaw, msg0(Id, objc.cls("NSProcessInfo"), "processInfo"), "operatingSystemVersion");
                v = macos_sysinfo.resolveOsVersion(
                    @intCast(@max(raw.major, 0)),
                    @intCast(@max(raw.minor, 0)),
                    @intCast(@max(raw.patch, 0)),
                    sysctlString("kern.osrelease", &buf),
                );
            }
            var vbuf: [32]u8 = undefined;
            const version = try alloc.dupe(u8, try macos_sysinfo.formatVersion(&vbuf, v));
            errdefer alloc.free(version);
            return .{
                .name = "macOS",
                .version = version,
                .arch = @tagName(builtin.cpu.arch),
                .locale = try preferredLocale(alloc),
                .theme = if (self.isDarkAppearance()) .dark else .light,
                .accent_color = accentColorArgb(),
            };
        }

        fn preferredLocale(alloc: std.mem.Allocator) ![]u8 {
            const langs = msg0(?Id, objc.cls("NSLocale"), "preferredLanguages") orelse return alloc.dupe(u8, "en-US");
            const first = msg0(?Id, langs, "firstObject") orelse return alloc.dupe(u8, "en-US");
            const c = msg0(?[*:0]const u8, first, "UTF8String") orelse return alloc.dupe(u8, "en-US");
            return macos_sysinfo.formatLocale(alloc, macos_sysinfo.parseLocale(std.mem.span(c)));
        }

        fn accentColorArgb() u32 {
            const c = msg0(?Id, objc.cls("NSColor"), "controlAccentColor") orelse return 0;
            const space = msg0(?Id, objc.cls("NSColorSpace"), "sRGBColorSpace") orelse return 0;
            const srgb = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) ?Id)(c, objc.sel("colorUsingColorSpace:"), space) orelse return 0;
            return macos_sysinfo.packArgb(
                1,
                msg0(f64, srgb, "redComponent"),
                msg0(f64, srgb, "greenComponent"),
                msg0(f64, srgb, "blueComponent"),
            );
        }

        /// NSScreen（单位：点，与窗口坐标一致）。AppKit 全局坐标左下原点 → 左上原点，
        /// 以主屏高度换算；screens[0] 即主屏（菜单栏所在）。rotation 恒 0（未接 CGDisplayRotation）。
        fn collectMonitors(self: *Self, alloc: std.mem.Allocator, window_id: u32) ![]sysinfo_mod.Monitor {
            const screens = msg0(?Id, objc.cls("NSScreen"), "screens") orelse return alloc.alloc(sysinfo_mod.Monitor, 0);
            const n: usize = @intCast(msg0(c_ulong, screens, "count"));
            const out = try alloc.alloc(sysinfo_mod.Monitor, n);
            errdefer alloc.free(out);
            const primary_h = screenHeight();
            var current: ?usize = null;
            if (self.targetWindow(window_id)) |win| {
                if (msg0(?Id, win, "screen")) |scr| {
                    const idx = msg1(c_long, screens, "indexOfObject:", scr);
                    if (idx >= 0) current = @intCast(idx);
                }
            }
            for (0..n) |i| {
                const scr = msg1(Id, screens, "objectAtIndex:", @as(c_long, @intCast(i)));
                const f = structMsg(NSRect, scr, "frame");
                const vf = structMsg(NSRect, scr, "visibleFrame");
                const scale = msg0(f64, scr, "backingScaleFactor");
                out[i] = .{
                    .index = @intCast(i),
                    .primary = i == 0,
                    .x = toI32(f.origin.x),
                    .y = macos_sysinfo.flipY(primary_h, f.origin.y, f.size.h),
                    .width = dimToU32(f.size.w),
                    .height = dimToU32(f.size.h),
                    .work_x = toI32(vf.origin.x),
                    .work_y = macos_sysinfo.flipY(primary_h, vf.origin.y, vf.size.h),
                    .work_width = dimToU32(vf.size.w),
                    .work_height = dimToU32(vf.size.h),
                    .dpi = macos_sysinfo.dpiFromScale(scale),
                    .scale = scale,
                    .current = current == i,
                };
            }
            return out;
        }

        /// GPU：IOKit IOAccelerator 服务（Apple Silicon 的 AGX* / Intel 机上的独显核显加速器节点）。
        /// 名字取 model（CFString 或 CFData），缺则用 IOClass；vendor-id 缺失且类名 AGX* 即 Apple；
        /// VRAM,totals 只在独显上有 → 统一内存的 Apple Silicon 为 0。没有加速器节点 → 空数组。
        fn collectGpus(self: *Self, alloc: std.mem.Allocator) ![]sysinfo_mod.GpuInfo {
            _ = self;
            var list: std.ArrayListUnmanaged(sysinfo_mod.GpuInfo) = .empty;
            errdefer {
                for (list.items) |g| macos_sysinfo.freeGpu(alloc, g);
                list.deinit(alloc);
            }
            var it: c_uint = 0;
            const matching = IOServiceMatching("IOAccelerator") orelse return list.toOwnedSlice(alloc);
            if (IOServiceGetMatchingServices(0, matching, &it) != 0) return list.toOwnedSlice(alloc);
            defer _ = IOObjectRelease(it);
            while (true) {
                const entry = IOIteratorNext(it);
                if (entry == 0) break;
                defer _ = IOObjectRelease(entry);

                var cbuf: [256]u8 = undefined;
                var mbuf: [256]u8 = undefined;
                var class_name: []const u8 = "";
                var props = macos_sysinfo.GpuProps{};
                if (ioProperty(entry, "IOClass")) |cf| {
                    defer CFRelease(cf);
                    if (cfToBuf(cf, &cbuf)) |cn| class_name = cn;
                }
                if (ioProperty(entry, "model")) |cf| {
                    defer CFRelease(cf);
                    if (cfToBuf(cf, &mbuf)) |m| props.model = m;
                }
                if (ioProperty(entry, "vendor-id")) |cf| {
                    defer CFRelease(cf);
                    props.vendor_id = cfDataU16Le(cf);
                } else if (std.mem.startsWith(u8, class_name, "AGX")) {
                    props.vendor_id = 0x106b;
                }
                if (props.model == null and class_name.len > 0) props.model = class_name;
                if (ioProperty(entry, "VRAM,totals")) |cf| {
                    defer CFRelease(cf);
                    if (cfDataBytes(cf)) |bytes| {
                        if (bytes.len >= 4) props.vram_mb = std.mem.readInt(u32, bytes[0..4], .little) / 1024;
                    }
                }
                const g = try macos_sysinfo.gpuInfo(alloc, props);
                list.append(alloc, g) catch |e| {
                    macos_sysinfo.freeGpu(alloc, g);
                    return e;
                };
                log.print("[macos] gpu[{d}] class={s} vendor=0x{x:0>4} vram={d}MB name={s}", .{
                    list.items.len - 1, class_name, props.vendor_id orelse 0, g.vram_mb, g.name,
                });
            }
            return list.toOwnedSlice(alloc);
        }

        /// NSWorkspace：url（无 scheme 补 https://）/ path（file URL）/ reveal（Finder 选中）。
        fn openShellTarget(self: *Self, target: shell_mod.Target) !void {
            const ws = msg0(Id, objc.cls("NSWorkspace"), "sharedWorkspace");
            switch (target) {
                .url => |u| {
                    const norm = macos_sysinfo.normalizeUrlTarget(self.alloc, u) catch return error.ShellExecuteFailed;
                    defer self.alloc.free(norm);
                    const url = msg1(?Id, objc.cls("NSURL"), "URLWithString:", objc.nsString(norm.ptr, norm.len)) orelse
                        return error.ShellExecuteFailed;
                    if (!objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) bool)(ws, objc.sel("openURL:"), url))
                        return error.ShellExecuteFailed;
                    log.print("[shell] openUrl -> NSWorkspace ({s})", .{norm});
                },
                .path => |p| {
                    const url = msg1(Id, objc.cls("NSURL"), "fileURLWithPath:", objc.nsString(p.ptr, p.len));
                    if (!objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) bool)(ws, objc.sel("openURL:"), url))
                        return error.ShellExecuteFailed;
                    log.print("[shell] openPath -> NSWorkspace ({s})", .{p});
                },
                .reveal => |p| {
                    const url = msg1(Id, objc.cls("NSURL"), "fileURLWithPath:", objc.nsString(p.ptr, p.len));
                    const arr = objc.msgSend(*const fn (Class, Sel, Id) callconv(.c) Id)(objc.cls("NSArray"), objc.sel("arrayWithObject:"), url);
                    _ = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) void)(ws, objc.sel("activateFileViewerSelectingURLs:"), arr);
                    log.print("[shell] reveal -> Finder ({s})", .{p});
                },
            }
        }

        /// 订阅 NSWorkspace 通知中心（名称传 nil = 全收，映射不到统一事件的直接忽略）
        /// 与分布式主题通知。正常模式下系统明暗切换由此发 themeChanged。
        fn installSystemObservers(self: *Self) void {
            const obs = msg0(Id, objc.cls("ZiltSystemObserver"), "new");
            self.system_observer = obs;
            const ws = msg0(Id, objc.cls("NSWorkspace"), "sharedWorkspace");
            const nc = msg0(Id, ws, "notificationCenter");
            objc.msgSend(*const fn (Id, Sel, Id, Sel, ?Id, ?Id) callconv(.c) void)(
                nc,
                objc.sel("addObserver:selector:name:object:"),
                obs,
                objc.sel("onWorkspaceNote:"),
                @as(?Id, null),
                @as(?Id, null),
            );
            const dnc = msg0(Id, objc.cls("NSDistributedNotificationCenter"), "defaultCenter");
            objc.msgSend(*const fn (Id, Sel, Id, Sel, ?Id, ?Id) callconv(.c) void)(
                dnc,
                objc.sel("addObserver:selector:name:object:"),
                obs,
                objc.sel("onThemeNote:"),
                objc.nsStringZ("AppleInterfaceThemeChangedNotification"),
                @as(?Id, null),
            );
        }

        /// 冒烟探针：.info 四种 + .cursor_position + Shell 解析 + 系统事件观察者接线。
        /// CI 无法真的睡眠/切系统外观：power 只断言「NSWorkspace 通知到达观察者」，
        /// theme observer 断言分布式通知回路（smokeLoop 里落 [macos] theme observer ok=），
        /// Shell 只断言能解析出默认处理程序——不在 runner 上真的打开 URL。
        fn runSystemProbe(self: *Self) bool {
            const alloc = self.alloc;
            var ok = true;
            const needs = struct {
                fn has(j: []const u8, needle: []const u8) bool {
                    return std.mem.indexOf(u8, j, needle) != null;
                }
            };
            if (self.collectSystemInfo(.os, alloc, 0)) |j| {
                defer alloc.free(j);
                ok = ok and needs.has(j, "\"name\":\"macOS\"") and !needs.has(j, "\"version\":\"0.0.0\"") and !needs.has(j, "\"locale\":\"\"");
                log.print("[macos] sysinfo os={s}", .{j});
            } else |_| ok = false;
            if (self.collectSystemInfo(.monitors, alloc, 0)) |j| {
                defer alloc.free(j);
                ok = ok and needs.has(j, "\"primary\":true") and !needs.has(j, "\"width\":0,") and !needs.has(j, "\"workHeight\":0");
                log.print("[macos] sysinfo monitors={s}", .{j});
            } else |_| ok = false;
            if (self.collectSystemInfo(.gpu, alloc, 0)) |j| {
                defer alloc.free(j);
                ok = ok and std.mem.startsWith(u8, j, "[");
                log.print("[macos] sysinfo gpu={s}", .{j});
            } else |_| ok = false;
            if (self.collectSystemInfo(.all, alloc, 0)) |j| {
                defer alloc.free(j);
                ok = ok and needs.has(j, "\"os\":") and needs.has(j, "\"monitors\":");
            } else |_| ok = false;
            log.print("[macos] sysinfo ok={s}", .{boolStr(ok)});

            var cursor_ok = false;
            if (systemEntry(@ptrCast(self), 0, alloc, .{ .cursor_position = {} })) |res| {
                defer alloc.free(res.json);
                cursor_ok = needs.has(res.json, "\"x\":") and needs.has(res.json, "\"y\":");
                log.print("[macos] cursor {s}", .{res.json});
            } else |_| {}
            log.print("[macos] cursor ok={s}", .{boolStr(cursor_ok)});

            const ws = msg0(Id, objc.cls("NSWorkspace"), "sharedWorkspace");
            const probe_url = msg1(?Id, objc.cls("NSURL"), "URLWithString:", objc.nsStringZ("https://example.com"));
            const shell_ok = msg1(?Id, ws, "URLForApplicationToOpenURL:", probe_url) != null;
            log.print("[macos] shell ok={s} wiring-only", .{boolStr(shell_ok)});

            const nc = msg0(Id, ws, "notificationCenter");
            objc.msgSend(*const fn (Id, Sel, Id, ?Id) callconv(.c) void)(
                nc,
                objc.sel("postNotificationName:object:"),
                objc.nsStringZ("ZiltSmokeWorkspaceNote"),
                @as(?Id, null),
            );
            const dnc = msg0(Id, objc.cls("NSDistributedNotificationCenter"), "defaultCenter");
            objc.msgSend(*const fn (Id, Sel, Id, ?Id, ?Id, bool) callconv(.c) void)(
                dnc,
                objc.sel("postNotificationName:object:userInfo:deliverImmediately:"),
                objc.nsStringZ("AppleInterfaceThemeChangedNotification"),
                @as(?Id, null),
                @as(?Id, null),
                true,
            );
            self.sys_probe_posted = true;
            log.print("[macos] power ok={s} wiring-only", .{boolStr(self.workspace_notes >= 1)});

            const label = msg0(?Id, self.webview, "accessibilityLabel");
            var acc_ok = false;
            if (label) |l| {
                if (msg0(?[*:0]const u8, l, "UTF8String")) |c| acc_ok = std.mem.eql(u8, std.mem.span(c), config.title);
            }
            log.print("[macos] accessibility ok={s} label={s}", .{ boolStr(acc_ok), config.title });

            return ok and cursor_ok and shell_ok and self.workspace_notes >= 1 and acc_ok;
        }

        // ------------------------------------------------------------------
        // v0.5.7：更新器（复用 ed25519 核心；.app 束整树 staging + 裸二进制回退）
        // ------------------------------------------------------------------

        /// 当前 exe 路径（0.17 executablePathAlloc 走 Io；per-call Threaded）。
        fn currentExePath(_: *Self, alloc: std.mem.Allocator) ![]u8 {
            var threaded: std.Io.Threaded = .init(alloc, .{});
            defer threaded.deinit();
            return std.process.executablePathAlloc(threaded.io(), alloc);
        }

        /// 是否已有暂存备份（.zilt-old）：.app 束查束根备份，裸二进制查 exe 备份。
        fn hasStagedBackup(self: *Self, exe_path: []const u8) bool {
            var threaded: std.Io.Threaded = .init(self.alloc, .{});
            defer threaded.deinit();
            const target = updater.appBundleRoot(exe_path) orelse exe_path;
            const old = std.fmt.allocPrint(self.alloc, "{s}.zilt-old", .{target}) catch return false;
            defer self.alloc.free(old);
            std.Io.Dir.cwd().access(threaded.io(), old, .{}) catch return false;
            return true;
        }

        /// 组装 updater.Env（镜像 Linux buildUpdaterEnv；pk/url 支持 env 覆盖）。
        fn buildUpdaterEnv(self: *Self, uc: Config.Update) !updater.Env {
            var pk: [32]u8 = undefined;
            var pk_from_env = false;
            if (std.c.getenv("ZILT_UPDATE_PK")) |hex| {
                const h = std.mem.span(hex);
                if (h.len == 64) {
                    _ = std.fmt.hexToBytes(&pk, h) catch return error.InvalidPublicKey;
                    pk_from_env = true;
                }
            }
            if (!pk_from_env) {
                if (uc.public_key_hex.len != 64) return error.InvalidPublicKey;
                _ = std.fmt.hexToBytes(&pk, uc.public_key_hex) catch return error.InvalidPublicKey;
            }
            var manifest_url: []const u8 = uc.manifest_url;
            if (std.c.getenv("ZILT_UPDATE_URL")) |u| {
                if (self.alloc.dupe(u8, std.mem.span(u))) |owned| {
                    self.updater_url_override = owned;
                    manifest_url = owned;
                } else |_| {}
            }
            const channel: updater.UpdateChannel = if (std.mem.eql(u8, uc.channel, "beta")) .beta else .stable;
            var skipped_version: ?[]const u8 = null;
            if (self.storage_root) |root| {
                const skip_path = std.fmt.allocPrint(self.alloc, "{s}/skipped.json", .{root}) catch null;
                if (skip_path) |sp| {
                    defer self.alloc.free(sp);
                    if (self.readTextFile(sp)) |body| {
                        defer self.alloc.free(body);
                        if (updater.parseSkipped(self.alloc, body)) |sk| {
                            skipped_version = self.alloc.dupe(u8, sk.version) catch null;
                        }
                    }
                }
            }
            return .{
                .channel = channel,
                .manifest_url = manifest_url,
                .public_key = pk,
                .current_version = uc.current_version,
                .exe_path = try self.currentExePath(self.alloc),
                .github_repo = uc.github_repo,
                .skipped_version = skipped_version,
                .exe_name = uc.exe_name,
                .fetcher = .{ .ctx = @ptrCast(self), .fetchFn = updaterFetchMacos },
            };
        }

        /// run() 早期一次：config.update 存在则组装 env（缺失 = 更新器未配置）。
        fn initUpdater(self: *Self) void {
            const uc = config.update orelse {
                log.print("[updater] not configured", .{});
                return;
            };
            self.armHealthConfirm();
            self.updater_env = self.buildUpdaterEnv(uc) catch |err| {
                log.print("[updater] env build failed: {s}", .{@errorName(err)});
                return;
            };
            self.updater_auto_restart = uc.auto_restart;
            log.print("[updater] ready (channel={s} auto_restart={})", .{ @tagName(self.updater_env.?.channel), uc.auto_restart });
        }

        /// v0.11.5：更新健康确认（对齐 Windows / Linux）——新版本跑满 10s 才清理
        /// `.zilt-old` 备份（.app 为目录备份），避免刚启动就删掉回滚凭据。
        fn armHealthConfirm(self: *Self) void {
            const t = std.Thread.spawn(.{ .stack_size = 256 * 1024 }, healthConfirmThread, .{self}) catch |err| {
                log.print("[updater] health timer spawn failed: {s}", .{@errorName(err)});
                return;
            };
            t.detach();
            log.print("[updater] health timer armed (10s)", .{});
        }

        fn healthConfirmThread(self: *Self) void {
            var threaded: std.Io.Threaded = .init(self.alloc, .{});
            defer threaded.deinit();
            std.Io.sleep(threaded.io(), .fromMilliseconds(10_000), .awake) catch {};
            const exe = self.currentExePath(self.alloc) catch return;
            defer self.alloc.free(exe);
            if (updater.appBundleRoot(exe)) |bundle| {
                updater.cleanupOldBundle(threaded.io(), self.alloc, bundle);
            } else {
                updater.cleanupOld(self.alloc, exe);
            }
            log.print("[updater] health confirmed, backup cleaned", .{});
        }

        fn runUpdaterOp(self: *Self, op: system_api.UpdaterOp, alloc: std.mem.Allocator) !system_api.Result {
            switch (op) {
                .info => {
                    const uenv = self.updater_env orelse return .{ .json = try alloc.dupe(u8, "{\"configured\":false}") };
                    const exe_path = try self.currentExePath(alloc);
                    defer alloc.free(exe_path);
                    const restart_required = self.hasStagedBackup(exe_path);
                    const url_json = try std.json.Stringify.valueAlloc(alloc, uenv.manifest_url, .{});
                    defer alloc.free(url_json);
                    const ver_json = try std.json.Stringify.valueAlloc(alloc, uenv.current_version, .{});
                    defer alloc.free(ver_json);
                    return .{ .json = try std.fmt.allocPrint(alloc,
                        "{{\"configured\":true,\"manifest_url\":{s},\"current_version\":{s},\"channel\":\"{s}\",\"restart_required\":{s}}}",
                        .{ url_json, ver_json, @tagName(uenv.channel), if (restart_required) "true" else "false" }) };
                },
                .check => {
                    if (self.updater_env == null) return .{ .ok = false };
                    const t = std.Thread.spawn(.{ .stack_size = 1024 * 1024 }, updaterFlow, .{self}) catch |err| {
                        log.print("[updater] manual check spawn failed: {s}", .{@errorName(err)});
                        return .{ .ok = false };
                    };
                    t.detach();
                    log.print("[updater] manual check started (from JS)", .{});
                    return .{ .ok = true };
                },
                .skip => |version| {
                    const root = self.storage_root orelse return .{ .ok = false };
                    const path = std.fmt.allocPrint(alloc, "{s}/skipped.json", .{root}) catch return .{ .ok = false };
                    defer alloc.free(path);
                    const body = try std.fmt.allocPrint(alloc, "{{\"version\":\"{s}\"}}", .{version});
                    defer alloc.free(body);
                    if (!self.writeTextFile(path, body)) {
                        log.print("[updater] skipped.json write failed", .{});
                        return .{ .ok = false };
                    }
                    log.print("[updater] version {s} skipped", .{version});
                    if (self.updater_env) |*uenv| uenv.skipped_version = self.alloc.dupe(u8, version) catch null;
                    return .{ .ok = true };
                },
            }
        }

        /// 读取二进制文件全部字节（NSData；更新差分基线用）。
        fn readFileBytesAlloc(self: *Self, path: []const u8, max: usize) ?[]u8 {
            const data = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) ?Id)(
                objc.cls("NSData"), objc.sel("dataWithContentsOfFile:"), objc.nsString(path.ptr, path.len),
            ) orelse return null;
            const len: c_ulong = msg0(c_ulong, data, "length");
            if (len == 0 or len > max) return null;
            const raw = msg0(?*const anyopaque, data, "bytes") orelse return null;
            const bytes: []const u8 = @as([*]const u8, @ptrCast(raw))[0..@intCast(len)];
            return self.alloc.dupe(u8, bytes) catch null;
        }

        /// v1.0.1-i：差分更新（裸二进制路径，对齐 Linux v0.3.1 / Windows v0.1.5）：
        /// 基线 sha 校验 → 下载补丁 → 补丁 sha256+ed25519 验签 → applyPatch →
        /// 结果 sha256+ed25519 复核 → stageBytes。任一步失败返回 false（回退全量）。
        /// `.app` 束不走差分（代码签名/公证覆盖整束，单文件替换会使签名失效）。
        fn tryPatchUpdateMacos(self: *Self, p: *const updater.PatchInfo, m: *const updater.Manifest, uenv: *const updater.Env) bool {
            const alloc = self.alloc;
            log.print("[updater] patch path: {s} -> {s}", .{ p.from, m.version });

            const current = self.readFileBytesAlloc(uenv.exe_path, 512 * 1024 * 1024) orelse {
                log.print("[updater] patch: read current exe failed", .{});
                return false;
            };
            defer alloc.free(current);
            log.print("[updater] patch: current exe {d} bytes", .{current.len});

            const cur_hex = updater.sha256Hex(alloc, current) catch return false;
            defer alloc.free(cur_hex);
            if (!std.ascii.eqlIgnoreCase(cur_hex, p.from_sha256)) {
                log.print("[updater] patch base mismatch (current {s} != from {s}) -> full download", .{ cur_hex, p.from_sha256 });
                return false;
            }

            const patch_bytes = uenv.fetcher.fetchFn(uenv.fetcher.ctx, alloc, p.url) catch |e| {
                log.print("[updater] patch fetch failed ({s}): {s}", .{ p.url, @errorName(e) });
                return false;
            };
            defer alloc.free(patch_bytes);
            log.print("[updater] patch: downloaded {d} bytes", .{patch_bytes.len});
            const patch_hex = updater.sha256Hex(alloc, patch_bytes) catch return false;
            defer alloc.free(patch_hex);
            if (!std.ascii.eqlIgnoreCase(patch_hex, p.sha256)) {
                log.print("[updater] patch sha256 mismatch ({s} != {s})", .{ patch_hex, p.sha256 });
                return false;
            }
            updater.verifyArtifact(patch_bytes, p.signature, uenv.public_key) catch {
                log.print("[updater] patch signature invalid", .{});
                return false;
            };

            const new_bytes = patch_mod.applyPatch(alloc, current, patch_bytes) catch |e| {
                log.print("[updater] patch apply failed: {s}", .{@errorName(e)});
                return false;
            };
            defer alloc.free(new_bytes);

            const new_hex = updater.sha256Hex(alloc, new_bytes) catch return false;
            defer alloc.free(new_hex);
            if (!std.ascii.eqlIgnoreCase(new_hex, m.sha256)) {
                log.print("[updater] patched result sha256 != manifest -> full download", .{});
                return false;
            }
            updater.verifyArtifact(new_bytes, m.signature, uenv.public_key) catch {
                log.print("[updater] patched result signature invalid", .{});
                return false;
            };
            updater.stageBytes(alloc, uenv.exe_path, new_bytes) catch |e| {
                log.print("[updater] patch stage failed: {s}", .{@errorName(e)});
                return false;
            };
            log.print("[updater] patched & staged ok ({d} -> {d} bytes)", .{ current.len, new_bytes.len });
            return true;
        }

        /// 后台更新流：检查 → 差分优先（裸二进制）/全量回退 → 验签 → staging
        /// （.app 束整树替换 / 裸二进制单文件）→ auto_restart 可配置重启接力。
        fn updaterFlow(self: *Self) void {
            if (self.updater_env == null) return;
            const uenv = &self.updater_env.?;
            const ctx = self.context(self.alloc, 0);
            var arena = std.heap.ArenaAllocator.init(self.alloc);
            defer arena.deinit();

            const m = updater.checkForUpdateEnv(arena.allocator(), uenv.*) catch |err| {
                log.print("[updater] check failed: {s}", .{@errorName(err)});
                ctx.emit("updaterFailed", .{ .stage = "check", .err = @errorName(err) });
                return;
            } orelse {
                log.print("[updater] up to date ({s})", .{uenv.current_version});
                return;
            };
            log.print("[updater] update available: {s} (current {s})", .{ m.version, uenv.current_version });
            ctx.emit("updateInfo", .{ .version = m.version, .notes = m.notes });

            var staged = false;
            if (m.patch) |*p| {
                if (std.mem.eql(u8, p.from, uenv.current_version)) {
                    if (updater.appBundleRoot(uenv.exe_path) != null) {
                        log.print("[updater] patch skipped: .app bundle signature covers whole bundle -> full download", .{});
                    } else {
                        staged = self.tryPatchUpdateMacos(p, &m, uenv);
                        if (!staged) log.print("[updater] patch path failed -> full download fallback", .{});
                    }
                } else {
                    log.print("[updater] patch base {s} != current {s} -> full download", .{ p.from, uenv.current_version });
                }
            }

            if (!staged) {
                const artifact = updater.downloadAndVerify(self.alloc, uenv.fetcher, m, uenv.public_key) catch |err| {
                    log.print("[updater] download/verify failed: {s}", .{@errorName(err)});
                    ctx.emit("updaterFailed", .{ .stage = "download", .err = @errorName(err) });
                    return;
                };
                defer self.alloc.free(artifact);
                log.print("[updater] artifact verified ({d} bytes, sha256+ed25519)", .{artifact.len});

                var threaded: std.Io.Threaded = .init(self.alloc, .{});
                defer threaded.deinit();
                const io = threaded.io();

                if (updater.appBundleRoot(uenv.exe_path)) |bundle| {
                    // .app 束：解压新束到同级临时目录 → 整束原子替换（codesign 封整束）
                    const tmp = std.fmt.allocPrint(self.alloc, "{s}.zilt-new", .{bundle}) catch {
                        ctx.emit("updaterFailed", .{ .stage = "stage", .err = "OutOfMemory" });
                        return;
                    };
                    defer self.alloc.free(tmp);
                    const cwd = std.Io.Dir.cwd();
                    cwd.deleteTree(io, tmp) catch {};
                    defer cwd.deleteTree(io, tmp) catch {};
                    updater.extractZipTree(io, self.alloc, artifact, tmp) catch |err| {
                        log.print("[updater] extract failed: {s}", .{@errorName(err)});
                        ctx.emit("updaterFailed", .{ .stage = "stage", .err = @errorName(err) });
                        return;
                    };
                    const new_app = std.fmt.allocPrint(self.alloc, "{s}/{s}", .{ tmp, std.fs.path.basename(bundle) }) catch {
                        ctx.emit("updaterFailed", .{ .stage = "stage", .err = "OutOfMemory" });
                        return;
                    };
                    defer self.alloc.free(new_app);
                    updater.stageAppBundle(io, self.alloc, bundle, new_app) catch |err| {
                        log.print("[updater] bundle stage failed: {s}", .{@errorName(err)});
                        ctx.emit("updaterFailed", .{ .stage = "stage", .err = @errorName(err) });
                        return;
                    };
                } else {
                    updater.stageUpdate(self.alloc, uenv.exe_path, uenv.exe_name, artifact) catch |err| {
                        log.print("[updater] stage failed: {s}", .{@errorName(err)});
                        ctx.emit("updaterFailed", .{ .stage = "stage", .err = @errorName(err) });
                        return;
                    };
                }
            }
            log.print("[updater] staged ✓ {s} — restart to apply", .{m.version});
            ctx.emit("updateStaged", .{ .version = m.version });
            // v1.0.1-i：与 Windows/Linux 对齐——auto_restart 暂存成功即拉起重启接力 helper
            if (self.updater_auto_restart) self.restartToApply();
        }

        /// v1.0.1-i：重启接力——分离拉起 `<exe> --zilt-restart <exe>`；helper 等旧实例
        /// 退出后拉起新版并观察 3s（失败回滚 `.zilt-old`，束/裸二进制同一语义）。
        fn restartToApply(self: *Self) void {
            const exe = self.currentExePath(self.alloc) catch |e| {
                log.print("[updater] restart: exe path failed: {s}", .{@errorName(e)});
                return;
            };
            defer self.alloc.free(exe);
            const ok = spawnDetachedMacos(&.{ exe, updater.restart_flag, exe });
            log.print("[updater] restart helper spawned ({})", .{ok});
        }

        /// 冒烟探针：.updater info 往返（CI 硬断言 [macos] updater ok=true）。
        /// 冒烟无 update 配置 → configured:false；验证 systemEntry→runUpdaterOp→JSON 通路。
        fn runUpdaterProbe(self: *Self) bool {
            const alloc = self.alloc;
            const res = self.runUpdaterOp(.info, alloc) catch {
                log.print("[macos] updater ok=false", .{});
                return false;
            };
            var ok = false;
            if (res == .json) {
                ok = std.mem.indexOf(u8, res.json, "\"configured\":") != null;
                alloc.free(res.json);
            }
            log.print("[macos] updater ok={s}", .{boolStr(ok)});
            return ok;
        }


        fn applyAppearance(_: *Self, win: Id) void {
            if (config.titlebar_overlay) {
                var mask = styleMaskOf(win);
                mask &= ~@as(c_ulong, 1);
                mask |= 1 << 15; // NSWindowStyleMaskFullSizeContentView
                _ = objc.msgSend(*const fn (Id, Sel, c_ulong) callconv(.c) void)(win, objc.sel("setStyleMask:"), mask);
                _ = msg1(void, win, "setTitlebarAppearsTransparent:", true);
                _ = msg1(void, win, "setTitleVisibility:", @as(c_long, 1));
                _ = msg1(void, win, "setMovableByWindowBackground:", true);
            } else if (config.transparent) {
                _ = msg1(void, win, "setTitlebarAppearsTransparent:", true);
            }
            if (config.transparent) {
                _ = msg1(void, win, "setOpaque:", false);
                _ = msg1(void, win, "setBackgroundColor:", msg0(Id, objc.cls("NSColor"), "clearColor"));
            }
            log.print("[macos] appearance overlay={} transparent={}", .{ config.titlebar_overlay, config.transparent });
        }

        /// v1.0.1-e：窗口形状 mask。macOS 无 SetWindowRgn 等价 API → 用 CALayer alpha mask
        /// 裁剪 WKWebView layer（渲染裁剪生效；点击命中区仍为窗口矩形，AppKit 限制）。
        fn applyWindowMask(self: *Self, win: Id, wv: Id, path: []const u8) ?Id {
            _ = self;
            const img = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) ?Id)(
                msg0(Id, objc.cls("NSImage"), "alloc"),
                objc.sel("initWithContentsOfFile:"),
                objc.nsString(path.ptr, path.len),
            ) orelse {
                log.print("[mask] image load failed: {s}", .{path});
                return null;
            };
            const cg = objc.msgSend(*const fn (Id, Sel, ?*const anyopaque, ?Id, ?Id) callconv(.c) ?*anyopaque)(
                img,
                objc.sel("CGImageForProposedRect:context:hints:"),
                null,
                null,
                null,
            ) orelse {
                log.print("[mask] CGImage conversion failed: {s}", .{path});
                return null;
            };
            const layer_cls = objc.objc_getClass("CALayer") orelse {
                log.print("[mask] CALayer unavailable", .{});
                return null;
            };
            _ = msg1(void, win, "setOpaque:", false);
            _ = msg1(void, win, "setBackgroundColor:", msg0(Id, objc.cls("NSColor"), "clearColor"));
            _ = msg1(void, wv, "setWantsLayer:", true);
            const layer = msg0(?Id, wv, "layer") orelse {
                log.print("[mask] webview layer unavailable", .{});
                return null;
            };
            const mask_layer = objc.allocInit(layer_cls);
            _ = msg1(void, mask_layer, "setContents:", cg);
            msgRect(void, mask_layer, "setFrame:", structMsg(NsRect, layer, "bounds"));
            _ = msg1(void, layer, "setMask:", mask_layer);
            log.print("[mask] applied for {s} (render clipping; hit region stays rectangular)", .{path});
            return mask_layer;
        }

        /// 窗口尺寸变化后同步 mask layer 的 frame（contentsGravity 默认 stretch）。
        fn syncMaskFrame(self: *Self, win: Id) void {
            for (self.wins.items) |it| {
                if (it.win != win) continue;
                const ml = it.mask_layer orelse return;
                const layer = msg0(?Id, it.webview, "layer") orelse return;
                msgRect(void, ml, "setFrame:", structMsg(NsRect, layer, "bounds"));
                return;
            }
        }

        fn createWindow(self: *Self) !void {
            const raw = msg0(Id, objc.cls("ZiltWindow"), "alloc");
            // styleMask: titled(1)|closable(2)|miniaturizable(4)|resizable(8)
            var mask: c_ulong = 1 | 2 | 4;
            if (config.resizable) mask |= 8;
            const win = objc.msgSend(*const fn (Id, Sel, Rect, c_ulong, c_ulong, bool) callconv(.c) Id)(
                raw,
                objc.sel("initWithContentRect:styleMask:backing:defer:"),
                .{
                    .x = 240,
                    .y = 240,
                    .w = @floatFromInt(config.width),
                    .h = @floatFromInt(config.height),
                },
                mask,
                2, // NSBackingStoreBuffered
                false,
            );
            if (@intFromPtr(win) == 0) return error.WindowCreationFailed;
            self.window = win;
            self.window_ready = true;

            _ = msg1(void, win, "setTitle:", objc.nsStringZ(config.title.ptr));
            _ = msg1(void, win, "setReleasedWhenClosed:", false);
            _ = msg1(void, win, "setDelegate:", msg0(Id, objc.cls("ZiltWindowDelegate"), "new"));
            self.applyAppearance(win);
            if (self.loadWindowState()) |v| {
                _ = objc.msgSend(*const fn (Id, Sel, NSRect, bool) callconv(.c) void)(
                    win,
                    objc.sel("setFrame:display:"),
                    .{
                        .origin = .{ .x = @floatFromInt(v[0]), .y = @floatFromInt(v[1]) },
                        .size = .{ .w = @floatFromInt(v[2]), .h = @floatFromInt(v[3]) },
                    },
                    true,
                );
                log.print("[macos] window state restored x={d} y={d} w={d} h={d}", .{ v[0], v[1], v[2], v[3] });
            } else {
                log.print("[macos] window state none", .{});
            }
            _ = msg1(void, win, "makeKeyAndOrderFront:", @as(?Id, null));
            _ = msg1(void, self.app, "activateIgnoringOtherApps:", true);
            log.print("[macos] window created {d}x{d}", .{ config.width, config.height });
        }

        fn createWebView(self: *Self) !void {
            self.webview = try self.makeWebView(config.width, config.height, .{});
            _ = msg1(void, self.window, "setContentView:", self.webview);
            log.print("[macos] webview created", .{});
            try self.loadUrlIn(self.webview, null);
            self.applyVibrancy();
        }

        /// 为一个 NSWindow 建 WKWebView：配置 + runtime 注入 + 消息/导航 delegate + scheme handler
        /// v1.0.1-e：窗口/子 webview 的存储隔离选择（无痕 > partition > proxy > 默认共享）。
        /// 顺序与 Windows/Linux 一致：无痕优先，partition 与 incognito 同给时取无痕。
        fn configureDataStore(self: *Self, cfg: Id, opts: WebViewOpts) ?Id {
            var store: ?Id = null;
            if (opts.incognito) {
                // v0.10.7：无痕（cookie/localStorage/缓存不落盘；关闭即消失）
                store = msg0(Id, objc.cls("WKWebsiteDataStore"), "nonPersistentDataStore");
            } else if (opts.partition) |raw| {
                if (raw.len > 0) {
                    const pname = profile.sanitizePartition(self.alloc, raw) catch null;
                    defer if (pname) |p| self.alloc.free(p);
                    if (pname) |p| {
                        store = self.dataStoreForIdentifier(profile.partitionUuid(config.app_id, p), "partition");
                    }
                }
            } else if (opts.proxy) |px| {
                if (px.len > 0) {
                    store = self.dataStoreForIdentifier(profile.proxyUuid(px), "proxy");
                }
            }
            if (store) |st| _ = msg1(void, cfg, "setWebsiteDataStore:", st);
            if (opts.proxy) |px| {
                if (px.len > 0) {
                    const target = store orelse msg0(Id, objc.cls("WKWebsiteDataStore"), "defaultDataStore");
                    if (!self.applyStoreProxy(target, px)) {
                        log.print("[profile] per-window proxy not applied ({s})", .{px});
                    }
                }
            }
            return store;
        }

        /// WKWebsiteDataStore dataStoreForIdentifier:（macOS 14+ / iOS 17+）。
        /// 低系统缺 selector 时返回 null 并记日志（回退默认存储，不伪称隔离）。
        fn dataStoreForIdentifier(_: *Self, uuid: [16]u8, tag: []const u8) ?Id {
            const cls = objc.cls("WKWebsiteDataStore");
            const sel_ident = objc.sel("dataStoreForIdentifier:");
            if (!classResponds(cls, sel_ident)) {
                log.print("[profile] dataStoreForIdentifier unavailable (macOS < 14?) tag={s}", .{tag});
                return null;
            }
            const uuid_cls = objc.objc_getClass("NSUUID") orelse return null;
            const ns_uuid = objc.msgSend(*const fn (Id, Sel, [*]const u8) callconv(.c) Id)(
                msg0(Id, uuid_cls, "alloc"),
                objc.sel("initWithUUIDBytes:"),
                &uuid,
            );
            const store = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) ?Id)(cls, sel_ident, ns_uuid);
            if (store == null) log.print("[profile] dataStoreForIdentifier nil tag={s}", .{tag});
            return store;
        }

        /// v1.0.1-e：每窗代理（`WKWebsiteDataStore.proxyConfigurations`，macOS 14+）。
        /// 运行时探测 selector/类，缺失时返回 false（不硬发消息，不崩）。
        fn applyStoreProxy(self: *Self, store: Id, raw: []const u8) bool {
            _ = self;
            const p = profile.parseProxy(raw) orelse {
                log.print("[profile] proxy parse failed: {s}", .{raw});
                return false;
            };
            const set_sel = objc.sel("setProxyConfigurations:");
            if (objc.class_getInstanceMethod(objc.objc_getClass("WKWebsiteDataStore"), set_sel) == null) {
                log.print("[profile] proxyConfigurations unavailable (macOS < 14?) proxy={s}", .{raw});
                return false;
            }
            const pcls = objc.objc_getClass("WKProxyConfiguration") orelse {
                // macOS 边界（1.0.1-e 实测）：`WKWebsiteDataStore.proxyConfigurations` 是
                // WebKit 的 Swift overlay API（Network.ProxyConfiguration，无 ObjC 构造入口），
                // 仅存在 setter selector、无对应 ObjC 配置类 → 无法从纯 ObjC 运行时创建。
                // window.create({proxy}) 仍获得独立 WKWebsiteDataStore（profile 隔离），
                // 但代理不生效；能力清单不登记 `.per_window_proxy`（不虚报）。
                log.print("[profile] per-window proxy unsupported on macOS: WebKit proxyConfigurations is Swift-overlay only (no ObjC config class) proxy={s}", .{raw});
                return false;
            };
            const host = objc.nsString(p.host.ptr, p.host.len);
            const factory_sel = objc.sel("configurationWithType:host:port:");
            const init_sel = objc.sel("initWithType:host:port:");
            var cfg: ?Id = null;
            if (classResponds(pcls, factory_sel)) {
                cfg = objc.msgSend(*const fn (Id, Sel, c_long, Id, c_long) callconv(.c) ?Id)(
                    pcls, factory_sel, @intCast(p.wkProxyType()), host, @intCast(p.port),
                );
            }
            if (cfg == null and objc.class_getInstanceMethod(pcls, init_sel) != null) {
                cfg = objc.msgSend(*const fn (Id, Sel, c_long, Id, c_long) callconv(.c) Id)(
                    msg0(Id, pcls, "alloc"), init_sel, @intCast(p.wkProxyType()), host, @intCast(p.port),
                );
            }
            const conf = cfg orelse {
                log.print("[profile] WKProxyConfiguration create failed proxy={s}", .{raw});
                return false;
            };
            const arr = objc.msgSend(*const fn (Class, Sel, Id) callconv(.c) Id)(
                objc.cls("NSArray"), objc.sel("arrayWithObject:"), conf,
            );
            _ = msg1(void, store, "setProxyConfigurations:", arr);
            log.print("[profile] proxy applied type={s} host={s} port={d}", .{ @tagName(p.kind), p.host, p.port });
            return true;
        }

        /// v1.0.1-e：删除持久化数据分区（`removeDataStoreForIdentifier:completionHandler:`，
        /// macOS 14+）。completion 用全局 no-op block（只等待 WebKit 异步删除，不阻塞）。
        fn removeDataStore(_: *Self, uuid: [16]u8, tag: []const u8) bool {
            const cls = objc.cls("WKWebsiteDataStore");
            const rm_sel = objc.sel("removeDataStoreForIdentifier:completionHandler:");
            if (!classResponds(cls, rm_sel)) {
                log.print("[profile] removeDataStoreForIdentifier unavailable tag={s}", .{tag});
                return false;
            }
            const uuid_cls = objc.objc_getClass("NSUUID") orelse return false;
            const ns_uuid = objc.msgSend(*const fn (Id, Sel, [*]const u8) callconv(.c) Id)(
                msg0(Id, uuid_cls, "alloc"),
                objc.sel("initWithUUIDBytes:"),
                &uuid,
            );
            _ = objc.msgSend(*const fn (Id, Sel, Id, ?*const anyopaque) callconv(.c) void)(
                cls, rm_sel, ns_uuid, noopBlock(),
            );
            return true;
        }

        /// v1.0.1-e：清默认数据存储的全部 Web 数据（`removeDataOfTypes:modifiedSince:
        /// completionHandler:`；allWebsiteDataTypes + 时间戳 0 = 全量）。
        fn clearDefaultWebsiteData(_: *Self) bool {
            const cls = objc.cls("WKWebsiteDataStore");
            const rm_sel = objc.sel("removeDataOfTypes:modifiedSince:completionHandler:");
            if (objc.class_getInstanceMethod(cls, rm_sel) == null) {
                log.print("[profile] removeDataOfTypes unavailable", .{});
                return false;
            }
            const store = msg0(Id, cls, "defaultDataStore");
            const types = msg0(Id, cls, "allWebsiteDataTypes");
            const epoch = objc.msgSend(*const fn (Class, Sel, f64) callconv(.c) Id)(
                objc.cls("NSDate"), objc.sel("dateWithTimeIntervalSince1970:"), 0.0,
            );
            _ = objc.msgSend(*const fn (Id, Sel, Id, Id, ?*const anyopaque) callconv(.c) void)(
                store, rm_sel, types, epoch, noopBlock(),
            );
            log.print("[profile] default website data cleared", .{});
            return true;
        }

        fn makeWebView(self: *Self, width: u32, height: u32, opts: WebViewOpts) !Id {
            const cfg = objc.allocInit(objc.cls("WKWebViewConfiguration"));
            _ = self.configureDataStore(cfg, opts);
            const ucc = objc.allocInit(objc.cls("WKUserContentController"));
            _ = objc.msgSend(*const fn (Id, Sel, Id, Id) callconv(.c) void)(
                ucc,
                objc.sel("addScriptMessageHandler:name:"),
                msg0(Id, objc.cls("ZiltMessageHandler"), "new"),
                objc.nsStringZ("zilt"),
            );
            const us_raw = msg0(Id, objc.cls("WKUserScript"), "alloc");
            const us = objc.msgSend(*const fn (Id, Sel, Id, c_ulong, bool) callconv(.c) Id)(
                us_raw,
                objc.sel("initWithSource:injectionTime:forMainFrameOnly:"),
                objc.nsString(ipc.runtime_js.ptr, ipc.runtime_js.len),
                0,
                false,
            );
            _ = msg1(void, ucc, "addUserScript:", us);
            _ = msg1(void, cfg, "setUserContentController:", ucc);
            _ = objc.msgSend(*const fn (Id, Sel, Id, Id) callconv(.c) void)(
                cfg,
                objc.sel("setURLSchemeHandler:forURLScheme:"),
                msg0(Id, objc.cls("ZiltSchemeHandler"), "new"),
                objc.nsStringZ(scheme),
            );
            // v0.10.7：应用自定义协议（`<name>://…`）。scheme 必须在建 WebView 前注册。
            for (config.protocols) |p| {
                if (std.mem.eql(u8, p.name, scheme)) continue;
                const name_z = self.alloc.allocSentinel(u8, p.name.len, 0) catch continue;
                defer self.alloc.free(name_z);
                @memcpy(name_z[0..p.name.len], p.name);
                _ = objc.msgSend(*const fn (Id, Sel, Id, Id) callconv(.c) void)(
                    cfg,
                    objc.sel("setURLSchemeHandler:forURLScheme:"),
                    msg0(Id, objc.cls("ZiltSchemeHandler"), "new"),
                    objc.nsStringZ(name_z.ptr),
                );
                log.print("[proto] scheme '{s}' registered", .{p.name});
            }
            const sub_cls = objc.cls("ZiltWebView");
            const wv_cls = if (@intFromPtr(sub_cls) != 0) sub_cls else objc.cls("WKWebView");
            const wv_raw = msg0(Id, wv_cls, "alloc");
            const wv = objc.msgSend(*const fn (Id, Sel, Rect, Id) callconv(.c) Id)(
                wv_raw,
                objc.sel("initWithFrame:configuration:"),
                .{
                    .x = 0,
                    .y = 0,
                    .w = @floatFromInt(width),
                    .h = @floatFromInt(height),
                },
                cfg,
            );
            if (@intFromPtr(wv) == 0) return error.WebViewCreationFailed;
            // Accessibility：VoiceOver 把 WebView 念作窗口标题而不是"web content"
            _ = msg1(void, wv, "setAccessibilityLabel:", objc.nsString(config.title.ptr, config.title.len));
            _ = msg1(void, wv, "setNavigationDelegate:", msg0(Id, objc.cls("ZiltNavigationDelegate"), "new"));
            _ = msg1(void, wv, "setUIDelegate:", msg0(Id, objc.cls("ZiltUIDelegate"), "new"));
            const drag_types = objc.msgSend(*const fn (Class, Sel, Id) callconv(.c) Id)(objc.cls("NSArray"), objc.sel("arrayWithObject:"), objc.nsStringZ("public.file-url"));
            _ = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) void)(wv, objc.sel("registerForDraggedTypes:"), drag_types);
            return wv;
        }

        fn loadUrlIn(self: *Self, wv: Id, override: ?[]const u8) !void {
            const entry = if (override) |u| try self.alloc.dupe(u8, u) else try self.entryUrl();
            defer self.alloc.free(entry);
            const nsurl = msg1(Id, objc.cls("NSURL"), "URLWithString:", objc.nsString(entry.ptr, entry.len));
            const req = msg1(Id, objc.cls("NSURLRequest"), "requestWithURL:", nsurl);
            _ = msg1(void, wv, "loadRequest:", req);
            log.print("[macos] loading {s}", .{entry});
        }


        /// 入口 URL：默认 `https://zilt.app/...` 映射到自有 scheme；其它 http(s)
        /// （开发服务器）原样加载。dev 直连模式（ZILT_DEV_URL）优先直连 dev server；
        /// 反代模式（ZILT_DEV_PROXY）仍加载自有 scheme，由 serveTask 转发上游。
        fn entryUrl(self: *Self) ![]u8 {
            if (self.dev_proxy == null) {
                if (self.dev_url) |d| return self.alloc.dupe(u8, d);
            }
            return asset_routes.resolveEntryUrl(self.alloc, config.url, scheme, scheme_host, "zilt.app");
        }

        // ------------------------------------------------------------------
        // 资产服务（WKURLSchemeHandler）
        // ------------------------------------------------------------------
        const HeaderKV = struct { name: []const u8, value: []const u8 };

        fn serveTask(self: *Self, task: Id) void {
            const req = msg0(Id, task, "request");
            const url = msg0(Id, req, "URL");
            const abs = msg0(Id, url, "absoluteString");
            const cstr = objc.msgSend(*const fn (Id, Sel) callconv(.c) [*:0]const u8)(abs, objc.sel("UTF8String"));
            const raw_url = std.mem.span(cstr);

            // v0.10.7：`zilt://` 走资产；其余 scheme 走 Config.protocols（真 scheme 式）
            const sep = std.mem.indexOf(u8, raw_url, "://") orelse {
                self.respondFull(task, url, 400, "text/plain; charset=utf-8", "bad uri", &.{});
                return;
            };
            const raw_scheme = raw_url[0..sep];
            if (!std.mem.eql(u8, raw_scheme, scheme)) {
                self.serveProtocol(task, req, url, raw_url, sep);
                return;
            }
            // dev 反代模式：主界面仍走自有 scheme，资产请求转发到上游 dev server
            if (self.dev_proxy != null) {
                self.serveFromDevProxy(task, url, raw_url);
                return;
            }

            const raw_path = asset_routes.pathFromCustomScheme(raw_url, scheme) orelse "/index.html";
            const path = asset_routes.decodePath(self.alloc, raw_path) catch {
                self.respondFull(task, url, 400, "text/plain; charset=utf-8", "bad request path", &.{});
                return;
            };
            defer self.alloc.free(path);

            // v0.10.7：路径式自定义协议（同源 `zilt://app/__proto/<name>/…`）。
            // 页面内 fetch 同 origin 可用；真 scheme 式保留给顶层导航。
            if (std.mem.startsWith(u8, path, protocol.prefix)) {
                self.servePathProtocol(task, req, url, raw_url, path);
                return;
            }

            var headers: std.ArrayListUnmanaged(HeaderKV) = .empty;
            defer headers.deinit(self.alloc);
            if (config.security.csp) |csp| {
                headers.append(self.alloc, .{ .name = "Content-Security-Policy", .value = csp }) catch {};
            }
            for (config.security.headers) |h| {
                headers.append(self.alloc, .{ .name = h.name, .value = h.value }) catch {};
            }

            if (self.findAsset(path)) |body| {
                log.print("[assets] {s} -> 200 ({s}) {d} bytes", .{
                    path, asset_routes.contentTypeOf(path), body.len,
                });
                self.respondFull(task, url, 200, asset_routes.contentTypeOf(path), body, headers.items);
            } else {
                log.print("[assets] {s} -> 404", .{path});
                self.respondFull(task, url, 404, "text/plain; charset=utf-8", "not found", headers.items);
            }
        }

        /// dev 反代模式：把 `zilt://app/<path>?<query>` 转发到 dev_url 上游（同步 GET，dev 专用；
        /// 与 Windows serveFromProxy / Linux serveFromDevProxy 同语义）。
        fn serveFromDevProxy(self: *Self, task: Id, url: Id, raw_url: []const u8) void {
            const base = self.dev_proxy orelse return;
            const path_with_query = asset_routes.pathWithQueryOf(raw_url);
            const target = asset_routes.joinProxyUrl(self.alloc, base, path_with_query) catch {
                self.respondFull(task, url, 500, "text/plain; charset=utf-8", "out of memory", &.{});
                return;
            };
            defer self.alloc.free(target);

            var threaded: std.Io.Threaded = .init(self.alloc, .{});
            defer threaded.deinit();
            var client: std.http.Client = .{ .allocator = self.alloc, .io = threaded.io() };
            defer client.deinit();

            var ct_buf: ?[]u8 = null;
            defer if (ct_buf) |ct| self.alloc.free(ct);
            const body = proxyFetch(self.alloc, &client, target, &ct_buf) catch |err| {
                log.print("[proxy] GET {s} failed: {s}", .{ path_with_query, @errorName(err) });
                self.respondFull(task, url, 502, "text/plain; charset=utf-8", "zilt dev proxy: upstream unreachable (dev only)", &.{});
                return;
            };
            defer self.alloc.free(body);

            var headers: std.ArrayListUnmanaged(HeaderKV) = .empty;
            defer headers.deinit(self.alloc);
            if (config.security.csp) |csp| headers.append(self.alloc, .{ .name = "Content-Security-Policy", .value = csp }) catch {};
            for (config.security.headers) |h| headers.append(self.alloc, .{ .name = h.name, .value = h.value }) catch {};
            const path_for_ct = asset_routes.pathFromCustomScheme(raw_url, scheme) orelse "/index.html";
            const ct: []const u8 = if (ct_buf) |v|
                (if (v.len > 0) v else asset_routes.contentTypeOf(path_for_ct))
            else
                asset_routes.contentTypeOf(path_for_ct);
            log.print("[proxy] GET {s} -> 200 ({s}) {d} bytes", .{ path_with_query, ct, body.len });
            self.respondFull(task, url, 200, ct, body, headers.items);
        }

        /// dev 反代上游 GET（std.http.Client；与 Windows proxyFetchInner 同实现，含内容解压）。
        fn proxyFetch(alloc: std.mem.Allocator, client: *std.http.Client, url: []const u8, out_ct: *?[]u8) ![]u8 {
            const uri = try std.Uri.parse(url);
            var req = try client.request(.GET, uri, .{ .redirect_behavior = @fromBackingInt(@intCast(3)) });
            defer req.deinit();
            try req.sendBodiless();
            var redirect_buffer: [8192]u8 = undefined;
            var response = try req.receiveHead(&redirect_buffer);
            out_ct.* = if (response.head.content_type) |ct|
                (alloc.dupe(u8, ct) catch null)
            else
                null;
            const decompress_buf: []u8 = switch (response.head.content_encoding) {
                .identity => &.{},
                else => alloc.alloc(u8, std.compress.flate.max_window_len) catch &.{},
            };
            defer if (decompress_buf.len > 0) alloc.free(decompress_buf);
            var transfer_buffer: [64]u8 = undefined;
            var decompressor: std.http.Decompress = undefined;
            const reader = response.readerDecompressing(&transfer_buffer, &decompressor, decompress_buf);
            var aw: std.Io.Writer.Allocating = .init(alloc);
            defer aw.deinit();
            _ = try reader.streamRemaining(&aw.writer);
            return aw.toOwnedSlice();
        }

        /// 自定义协议：`<name>://<path>?<query>`。WKURLSchemeTask 不暴露请求体，
        /// 因此 body 恒 null（GET 语义；POST 的自定义协议在 macOS 上不支持——如实标注）。
        fn serveProtocol(self: *Self, task: Id, req: Id, url: Id, raw_url: []const u8, sep: usize) void {
            const name = raw_url[0..sep];
            const p = protocol.find(config.protocols, name) orelse {
                log.print("[proto] '{s}' 未注册 <- {s}", .{ name, raw_url });
                self.respondFull(task, url, 404, "text/plain; charset=utf-8", "unknown protocol", &.{});
                return;
            };

            var rest: []const u8 = raw_url[sep + 3 ..];
            if (rest.len > 0 and rest[0] == '/') rest = rest[1..];
            var path: []const u8 = rest;
            var query: []const u8 = "";
            if (std.mem.indexOfScalar(u8, rest, '?')) |q| {
                path = rest[0..q];
                query = rest[q + 1 ..];
            }

            const method_ptr = msg0(?[*:0]const u8, req, "HTTPMethod");
            const method: []const u8 = if (method_ptr) |m| std.mem.span(m) else "GET";
            const ua_ptr = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) ?[*:0]const u8)(
                req,
                objc.sel("valueForHTTPHeaderField:"),
                objc.nsStringZ("User-Agent"),
            );
            const ua: ?[]const u8 = if (ua_ptr) |u| std.mem.span(u) else null;

            const resp = p.handle(.{
                .name = name,
                .path = path,
                .query = query,
                .method = method,
                .user_agent = ua,
                .body = null,
                .url = raw_url,
            }, self.alloc) catch {
                log.print("[proto] '{s}' handler failed", .{name});
                self.respondFull(task, url, 500, "text/plain; charset=utf-8", "protocol handler error", &.{});
                return;
            };
            defer if (resp.owned) self.alloc.free(resp.body);

            var headers: std.ArrayListUnmanaged(HeaderKV) = .empty;
            defer headers.deinit(self.alloc);
            for (resp.headers) |h| {
                headers.append(self.alloc, .{ .name = h.name, .value = h.value }) catch {};
            }
            log.print("[proto] {s} {s} -> {d} ({s}) {d} bytes", .{
                method, raw_url, resp.status, resp.content_type, resp.body.len,
            });
            self.respondFull(task, url, resp.status, resp.content_type, resp.body, headers.items);
        }

        /// 路径式自定义协议：`/__proto/<name>/<rest>?<query>`（同源，fetch 可用）。
        fn servePathProtocol(self: *Self, task: Id, req: Id, url: Id, raw_url: []const u8, path: []const u8) void {
            const rest = path[protocol.prefix.len..];
            var name: []const u8 = rest;
            var sub: []const u8 = "";
            if (std.mem.indexOfScalar(u8, rest, '/')) |i| {
                name = rest[0..i];
                sub = rest[i + 1 ..];
            }
            var query: []const u8 = "";
            if (std.mem.indexOfScalar(u8, raw_url, '?')) |q| query = raw_url[q + 1 ..];

            const p = protocol.find(config.protocols, name) orelse {
                log.print("[proto] path '{s}' 未注册", .{name});
                self.respondFull(task, url, 404, "text/plain; charset=utf-8", "unknown protocol", &.{});
                return;
            };
            const method_ptr = msg0(?[*:0]const u8, req, "HTTPMethod");
            const method: []const u8 = if (method_ptr) |m| std.mem.span(m) else "GET";
            const ua_ptr = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) ?[*:0]const u8)(
                req,
                objc.sel("valueForHTTPHeaderField:"),
                objc.nsStringZ("User-Agent"),
            );
            const ua: ?[]const u8 = if (ua_ptr) |u| std.mem.span(u) else null;

            const resp = p.handle(.{
                .name = name,
                .path = sub,
                .query = query,
                .method = method,
                .user_agent = ua,
                .body = null,
                .url = raw_url,
            }, self.alloc) catch {
                log.print("[proto] path '{s}' handler failed", .{name});
                self.respondFull(task, url, 500, "text/plain; charset=utf-8", "protocol handler error", &.{});
                return;
            };
            defer if (resp.owned) self.alloc.free(resp.body);

            var headers: std.ArrayListUnmanaged(HeaderKV) = .empty;
            defer headers.deinit(self.alloc);
            for (resp.headers) |h| {
                headers.append(self.alloc, .{ .name = h.name, .value = h.value }) catch {};
            }
            log.print("[proto] path GET {s} -> {d} ({s}) {d} bytes", .{
                raw_url, resp.status, resp.content_type, resp.body.len,
            });
            self.respondFull(task, url, resp.status, resp.content_type, resp.body, headers.items);
        }

        fn findAsset(self: *Self, path: []const u8) ?[]const u8 {
            var cands = asset_routes.Candidates.init(self.alloc, path, true) catch return null;
            defer cands.deinit();
            for (cands.paths) |maybe| {
                const route = maybe orelse continue;
                for (config.assets) |asset| {
                    if (!std.mem.eql(u8, asset.path, route)) continue;
                    return switch (asset.encoding) {
                        .identity => asset.content,
                        .gzip => self.decompress(route, asset.content) orelse continue,
                    };
                }
            }
            return null;
        }

        fn decompress(self: *Self, path: []const u8, gz: []const u8) ?[]const u8 {
            if (self.assets.get(path)) |raw| return raw;
            const raw = inflate.gunzip(self.alloc, gz) catch return null;
            const key = self.alloc.dupe(u8, path) catch {
                self.alloc.free(raw);
                return null;
            };
            self.assets.put(self.alloc, key, raw) catch {
                self.alloc.free(key);
                self.alloc.free(raw);
                return null;
            };
            return raw;
        }

        fn respondFull(self: *Self, task: Id, url: Id, status: u16, content_type: []const u8, body: []const u8, extra: []const HeaderKV) void {
            // v0.10.7：改用 NSHTTPURLResponse，CSP/security.headers 与自定义协议响应头
            // 才有地方落（NSURLResponse 不支持 headerFields）。
            const dict = msg0(Id, objc.cls("NSMutableDictionary"), "new");
            defer msg0(void, dict, "release");
            self.dictSet(dict, "Content-Type", content_type);
            var lenbuf: [24]u8 = undefined;
            const len = std.fmt.bufPrint(&lenbuf, "{d}", .{body.len}) catch "0";
            self.dictSet(dict, "Content-Length", len);
            for (extra) |h| self.dictSet(dict, h.name, h.value);

            const resp_raw = msg0(Id, objc.cls("NSHTTPURLResponse"), "alloc");
            const resp = objc.msgSend(*const fn (Id, Sel, Id, c_long, Id, Id) callconv(.c) Id)(
                resp_raw,
                objc.sel("initWithURL:statusCode:HTTPVersion:headerFields:"),
                url,
                @as(c_long, @intCast(status)),
                objc.nsStringZ("HTTP/1.1"),
                dict,
            );
            if (@intFromPtr(resp) == 0) {
                // NSHTTPURLResponse 初始化失败（极端 OOM）：结束任务，避免 scheme task 悬挂
                msg0(void, task, "didFinish");
                return;
            }
            _ = msg1(void, task, "didReceiveResponse:", resp);
            if (body.len > 0) _ = msg1(void, task, "didReceiveData:", objc.nsData(body.ptr, body.len));
            msg0(void, task, "didFinish");
            _ = msg0(void, resp, "release");
        }

        fn dictSet(self: *Self, dict: Id, name: []const u8, value: []const u8) void {
            _ = self;
            _ = objc.msgSend(*const fn (Id, Sel, Id, Id) callconv(.c) void)(
                dict,
                objc.sel("setObject:forKey:"),
                objc.nsString(value.ptr, value.len),
                objc.nsString(name.ptr, name.len),
            );
        }

        // ------------------------------------------------------------------
        // IPC
        // ------------------------------------------------------------------
        fn handleRaw(self: *Self, window_id: u32, raw: []const u8) void {
            var decoded = ipc.decode(self.alloc, raw) catch return;
            defer decoded.deinit();
            switch (decoded.msg) {
                .invoke => |inv| {
                    log.print("[macos] ipc invoke {s} id={d}", .{ inv.method, inv.id });
                    var arena = std.heap.ArenaAllocator.init(self.alloc);
                    defer arena.deinit();
                    const ctx = self.context(arena.allocator(), window_id);

                    const result: []const u8 = blk: {
                        if (builtin_cmds.dispatch(ctx, inv.method, inv.args_json)) |maybe| {
                            if (maybe) |json| break :blk json;
                        } else |err| {
                            log.print("[macos] builtin {s} failed: {s}", .{ inv.method, @errorName(err) });
                            self.reject(window_id, inv.id, @errorName(err));
                            return;
                        }
                        break :blk ipc.dispatch(config.commands, ctx, inv.method, inv.args_json) catch |err| {
                            log.print("[macos] invoke {s} failed: {s}", .{ inv.method, @errorName(err) });
                            self.reject(window_id, inv.id, @errorName(err));
                            return;
                        };
                    };
                    const resp = ipc.encodeResolve(self.alloc, inv.id, result) catch return;
                    defer self.alloc.free(resp);
                    self.deliver(window_id, resp);
                },
                .event => |ev| {
                    // v0.10.7：eval 回包（不进入业务事件分发）
                    if (std.mem.eql(u8, ev.name, "__zilt.macosEvalResult")) {
                        self.finishEval(ev.payload_json);
                        return;
                    }
                    // v1.0.1-e：子 webview eval 结果 → webviewEval 事件
                    if (std.mem.eql(u8, ev.name, "__zilt.macosChildEvalResult")) {
                        self.finishChildEval(ev.payload_json);
                        return;
                    }
                    if (std.mem.eql(u8, ev.name, "__zilt.macosProbe")) {
                        self.ipc_seen = true;
                        // 真实往返断言：greet 的返回必须回到页面（Zig→JS deliver → Promise）
                        self.ipc_ok = std.mem.indexOf(u8, ev.payload_json, "Hello, macos!") != null and
                            std.mem.indexOf(u8, ev.payload_json, "\"eval2\":2") != null and
                            std.mem.indexOf(u8, ev.payload_json, "\"protoOk\":true") != null and
                            std.mem.indexOf(u8, ev.payload_json, "\"chOk\":true") != null and
                            std.mem.indexOf(u8, ev.payload_json, "\"binOk\":true") != null;
                        log.print("[macos] ipc roundtrip greet={s} {s}", .{
                            boolStr(self.ipc_ok), ev.payload_json,
                        });
                        return;
                    }
                    var arena = std.heap.ArenaAllocator.init(self.alloc);
                    defer arena.deinit();
                    const ctx = self.context(arena.allocator(), window_id);
                    _ = ipc.dispatchEvent(config.events, ctx, ev.name, ev.payload_json);
                },
                else => {},
            }
        }

        fn webviewRequestEntry(backend: *anyopaque, window_id: u32, alloc: std.mem.Allocator, req: webview.Request) anyerror![]u8 {
            const self: *Self = @ptrCast(@alignCast(backend));
            return self.webviewRequest(window_id, alloc, req);
        }

        /// v0.10.7：`window.zilt.eval`（`__zilt.eval`）。WKWebView 的 completionHandler
        /// 是 block ABI，本项目不引入 block；改为把脚本包一层，结果经既有
        /// `postMessage` 通道回传 `__zilt.macosEvalResult`，再由 `finishEval` 唤醒 completion。
        fn evalAsyncEntry(backend: *anyopaque, window_id: u32, script: []const u8, completion: webview.Completion) anyerror!void {
            const self: *Self = @ptrCast(@alignCast(backend));
            const wv = self.webviewFor(window_id);
            if (@intFromPtr(wv) == 0) return error.WebViewNotAvailable;

            const rid = self.next_eval_id;
            self.next_eval_id += 1;
            self.eval_pending.put(self.alloc, rid, .{ .window_id = window_id, .completion = completion }) catch return error.OutOfMemory;
            errdefer _ = self.eval_pending.remove(rid);

            const script_json = std.json.Stringify.valueAlloc(self.alloc, script, .{}) catch return error.OutOfMemory;
            defer self.alloc.free(script_json);
            const wrapper = std.fmt.allocPrint(self.alloc,
                \\(function() {{
                \\  const rid = {d};
                \\  Promise.resolve().then(function() {{ return (0, eval)({s}); }}).then(function(v) {{
                \\    const s = JSON.stringify(v === undefined ? null : v);
                \\    window.webkit.messageHandlers.zilt.postMessage({{zilt:1, kind:"event", name:"__zilt.macosEvalResult",
                \\      payload:{{rid: rid, ok: true, result: (s === undefined ? "null" : s)}}}});
                \\  }}, function(e) {{
                \\    window.webkit.messageHandlers.zilt.postMessage({{zilt:1, kind:"event", name:"__zilt.macosEvalResult",
                \\      payload:{{rid: rid, ok: false, error: String((e && e.message) || e)}}}});
                \\  }});
                \\}})();
            , .{ rid, script_json }) catch return error.OutOfMemory;
            defer self.alloc.free(wrapper);

            _ = objc.msgSend(*const fn (Id, Sel, Id, ?*const anyopaque) callconv(.c) void)(
                wv,
                objc.sel("evaluateJavaScript:completionHandler:"),
                objc.nsString(wrapper.ptr, wrapper.len),
                null,
            );
        }

        /// `__zilt.macosEvalResult` → 唤醒对应 completion（JSON 文本仅在回调期间有效）。
        fn finishEval(self: *Self, payload_json: []const u8) void {
            var parsed = std.json.parseFromSlice(std.json.Value, self.alloc, payload_json, .{}) catch return;
            defer parsed.deinit();
            const obj = switch (parsed.value) {
                .object => |o| o,
                else => return,
            };
            const rid_val = obj.get("rid") orelse return;
            if (rid_val != .integer) return;
            const pe = self.eval_pending.fetchRemove(rid_val.integer) orelse return;
            const ok = if (obj.get("ok")) |v| (v == .bool and v.bool) else false;
            if (!ok) {
                pe.value.completion.callback(pe.value.completion.context, error.JsEvalFailed);
                return;
            }
            const rs = obj.get("result") orelse {
                pe.value.completion.callback(pe.value.completion.context, error.JsEvalFailed);
                return;
            };
            const text = if (rs == .string) rs.string else "null";
            const copy = self.alloc.dupe(u8, text) catch {
                pe.value.completion.callback(pe.value.completion.context, error.OutOfMemory);
                return;
            };
            defer self.alloc.free(copy);
            pe.value.completion.callback(pe.value.completion.context, copy);
        }

        /// v1.0.1-e：子 webview eval 结果（`{id,rid,ok,result|error}`）→ `webviewEval`
        /// 事件（payload `{rid,id,ok,value|error}`，与 Windows/Linux 同形；result 为 JSON 文本）。
        fn finishChildEval(self: *Self, payload_json: []const u8) void {
            var parsed = std.json.parseFromSlice(std.json.Value, self.alloc, payload_json, .{}) catch return;
            defer parsed.deinit();
            const obj = switch (parsed.value) {
                .object => |o| o,
                else => return,
            };
            const id_val = obj.get("id") orelse return;
            const rid_val = obj.get("rid") orelse return;
            if (id_val != .integer or rid_val != .integer) return;
            const ok = if (obj.get("ok")) |v| (v == .bool and v.bool) else false;
            var wid: u32 = 0;
            if (self.childById(id_val.integer)) |c| wid = c.window_id;
            const body: []u8 = blk: {
                if (ok) {
                    const rv = obj.get("result");
                    const text: []const u8 = if (rv) |r| (if (r == .string) r.string else "null") else "null";
                    break :blk std.fmt.allocPrint(
                        self.alloc,
                        "{{\"rid\":{d},\"id\":{d},\"ok\":true,\"value\":{s}}}",
                        .{ rid_val.integer, id_val.integer, text },
                    ) catch return;
                }
                const ev = obj.get("error");
                const err_text: []const u8 = if (ev) |e| (if (e == .string) e.string else "eval failed") else "eval failed";
                const ej = std.json.Stringify.valueAlloc(self.alloc, err_text, .{}) catch return;
                defer self.alloc.free(ej);
                break :blk std.fmt.allocPrint(
                    self.alloc,
                    "{{\"rid\":{d},\"id\":{d},\"ok\":false,\"error\":{s}}}",
                    .{ rid_val.integer, id_val.integer, ej },
                ) catch return;
            };
            defer self.alloc.free(body);
            self.emitWindowEvent(wid, "webviewEval", body);
        }

        /// 窗口销毁：把该窗口尚未回包的 eval 以明确错误结束，避免 completion 泄漏。
        fn failEvalsFor(self: *Self, window_id: u32) void {
            var keys: std.ArrayListUnmanaged(i64) = .empty;
            defer keys.deinit(self.alloc);
            var it = self.eval_pending.iterator();
            while (it.next()) |kv| {
                if (kv.value_ptr.window_id == window_id) keys.append(self.alloc, kv.key_ptr.*) catch continue;
            }
            for (keys.items) |k| {
                if (self.eval_pending.fetchRemove(k)) |pe| {
                    pe.value.completion.callback(pe.value.completion.context, error.WebViewNotAvailable);
                }
            }
        }

        /// v0.4.8：WKWebView 行为面。只实现真正落地的能力，其余返回明确的 NotAvailable，
        /// 不伪装成功（下载/媒体权限需 block 回调，随 v0.4.8 后续批次补）。
        fn webviewRequest(self: *Self, window_id: u32, alloc: std.mem.Allocator, req: webview.Request) anyerror![]u8 {
            const wv = self.webviewFor(window_id);
            if (@intFromPtr(wv) == 0) return error.WebViewNotAvailable;
            switch (req) {
                // v1.0.1-f：on_new_window hook 决策回传（完成挂起的策略请求）
                .new_window_decision => |dec| {
                    var found: ?PendingNewWindow = null;
                    for (self.pending_new_windows.items, 0..) |p, i| {
                        if (p.id == dec.request_id) {
                            found = p;
                            _ = self.pending_new_windows.swapRemove(i);
                            break;
                        }
                    }
                    const p = found orelse return error.UnknownNewWindowRequest;
                    defer self.alloc.free(p.url);
                    switch (dec.decision) {
                        .deny => {},
                        .external => if (p.url.len != 0) self.openShellTarget(.{ .url = p.url }) catch {},
                        .new_window => self.spawnPolicyWindow(p.url),
                    }
                    log.print("[new-window] hook request #{d} -> {s}", .{ dec.request_id, @tagName(dec.decision) });
                    return alloc.dupe(u8, "{}");
                },
                .reload => {
                    _ = objc.msgSend(*const fn (Id, Sel) callconv(.c) void)(wv, objc.sel("reload"));
                    return alloc.dupe(u8, "{}");
                },
                .stop => {
                    _ = objc.msgSend(*const fn (Id, Sel) callconv(.c) void)(wv, objc.sel("stopLoading"));
                    return alloc.dupe(u8, "{}");
                },
                .zoom => |z| {
                    if (!std.math.isFinite(z) or z <= 0.0) return error.InvalidZoomFactor;
                    _ = objc.msgSend(*const fn (Id, Sel, f64) callconv(.c) void)(wv, objc.sel("setPageZoom:"), z);
                    return alloc.dupe(u8, "{}");
                },
                .get_zoom => {
                    const z: f64 = objc.msgSend(*const fn (Id, Sel) callconv(.c) f64)(wv, objc.sel("pageZoom"));
                    return std.fmt.allocPrint(alloc, "{{\"zoom\":{d}}}", .{z});
                },
                .back => {
                    _ = objc.msgSend(*const fn (Id, Sel) callconv(.c) void)(wv, objc.sel("goBack"));
                    return alloc.dupe(u8, "{}");
                },
                .forward => {
                    _ = objc.msgSend(*const fn (Id, Sel) callconv(.c) void)(wv, objc.sel("goForward"));
                    return alloc.dupe(u8, "{}");
                },
                .load_html => |html| {
                    _ = objc.msgSend(*const fn (Id, Sel, Id, ?Id) callconv(.c) void)(wv, objc.sel("loadHTMLString:baseURL:"), objc.nsString(html.ptr, html.len), @as(?Id, null));
                    return alloc.dupe(u8, "{}");
                },
                .set_user_agent => |ua| {
                    const s_ua: ?Id = if (ua.len == 0) null else objc.nsString(ua.ptr, ua.len);
                    _ = objc.msgSend(*const fn (Id, Sel, ?Id) callconv(.c) void)(wv, objc.sel("setCustomUserAgent:"), s_ua);
                    return alloc.dupe(u8, "{}");
                },
                .devtools => |op| switch (op) {
                    .open => {
                        _ = objc.msgSend(*const fn (Id, Sel, bool) callconv(.c) void)(wv, objc.sel("setInspectable:"), true);
                        self.inspectable = true;
                        return alloc.dupe(u8, "{}");
                    },
                    .close => {
                        _ = objc.msgSend(*const fn (Id, Sel, bool) callconv(.c) void)(wv, objc.sel("setInspectable:"), false);
                        self.inspectable = false;
                        return alloc.dupe(u8, "{}");
                    },
                    .state => return std.fmt.allocPrint(alloc, "{{\"inspectable\":{s}}}", .{if (self.inspectable) "true" else "false"}),
                },
                .print => |kind| {
                    const info = msg0(Id, objc.cls("NSPrintInfo"), "sharedPrintInfo");
                    const op = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) ?Id)(wv, objc.sel("printOperationWithPrintInfo:"), info) orelse return error.PrintUnavailable;
                    if (kind == .system) {
                        _ = objc.msgSend(*const fn (Id, Sel) callconv(.c) bool)(op, objc.sel("runOperation"));
                    }
                    return alloc.dupe(u8, "{}");
                },
                .print_to_pdf => |p| {
                    // 不走 NSPrintOperation（保存任务在无交互 session 下会阻塞冒烟），
                    // 改用 dataWithPDFInsideRect: 同步导出当前视图矩形的 PDF。
                    const fr = frameOf(wv);
                    const rect = NSRect{ .origin = .{ .x = 0, .y = 0 }, .size = .{ .w = fr.size.w, .h = fr.size.h } };
                    const data = objc.msgSend(*const fn (Id, Sel, NSRect) callconv(.c) ?Id)(wv, objc.sel("dataWithPDFInsideRect:"), rect) orelse return error.PdfNotSupported;
                    const wrote = objc.msgSend(*const fn (Id, Sel, Id, bool) callconv(.c) bool)(data, objc.sel("writeToFile:atomically:"), objc.nsString(p.path.ptr, p.path.len), true);
                    var payload: [96]u8 = undefined;
                    if (std.fmt.bufPrint(&payload, "{{\"rid\":{d},\"ok\":{s}}}", .{ p.rid, boolStr(wrote) })) |js| {
                        self.emitWindowEvent(window_id, "webviewPdf", js);
                    } else |_| {}
                    return alloc.dupe(u8, "{}");
                },
                .cancel_download => |did| {
                    for (self.downloads.items) |rec| {
                        if (rec.id == did) {
                            _ = objc.msgSend(*const fn (Id, Sel, ?Id) callconv(.c) void)(rec.dl, objc.sel("cancel:"), @as(?Id, null));
                            return alloc.dupe(u8, "{}");
                        }
                    }
                    return error.DownloadNotFound;
                },
                // v0.10.6：CDP 子集——只支持 Page.captureScreenshot（与 Linux 同策略）。
                // WKWebView 的快照 API 是 block 回调（仓库无 block 调用支持），
                // 因此走 AppKit 的 cacheDisplayInRect:toBitmapImageRep:（纯消息、无回调）
                // → NSBitmapImageRep PNG → base64 → webviewCdp 事件（异步契约不变）。
                .cdp => |c| {
                    if (!std.mem.eql(u8, c.method, "Page.captureScreenshot")) return error.NotSupported;
                    self.capturePng(window_id, c.rid);
                    return alloc.dupe(u8, "{}");
                },
                // v1.0.1-e：清 Web 数据——partition 非空删除该分区；否则清默认存储全类型数据
                .clear_storage => |cs| {
                    if (cs.partition) |raw| {
                        if (raw.len > 0) {
                            if (!profile.validPartitionName(raw)) return error.InvalidPartitionName;
                            const pname = profile.sanitizePartition(alloc, raw) catch return error.OutOfMemory;
                            defer alloc.free(pname);
                            if (!self.removeDataStore(profile.partitionUuid(config.app_id, pname), pname)) return error.DataStoreUnavailable;
                            log.print("[profile] partition '{s}' data store removed", .{pname});
                            return alloc.dupe(u8, "{}");
                        }
                    }
                    if (!self.clearDefaultWebsiteData()) return error.DataStoreUnavailable;
                    return alloc.dupe(u8, "{}");
                },
                else => return error.WebViewNotAvailable,
            }
        }

        // ------------------------------------------------------------------
        // v0.10.6：窗口快照（AppKit 路径，无 block）
        // ------------------------------------------------------------------
        const NsRect = extern struct {
            origin: extern struct { x: f64, y: f64 },
            size: extern struct { width: f64, height: f64 },
        };

        fn msgRect(comptime R: type, obj: Id, name: [*:0]const u8, rect: NsRect) R {
            return objc.msgSend(*const fn (Id, Sel, NsRect) callconv(.c) R)(obj, objc.sel(name), rect);
        }

        fn msgRectId(comptime R: type, obj: Id, name: [*:0]const u8, rect: NsRect, second: Id) R {
            return objc.msgSend(*const fn (Id, Sel, NsRect, Id) callconv(.c) R)(obj, objc.sel(name), rect, second);
        }

        /// v1.0.1-h：捕获 WebView 为 PNG 字节（调用方用 self.alloc 释放）；失败返回 null。
        fn capturePngBytes(self: *Self, window_id: u32) ?[]u8 {
            const wv = self.webviewFor(window_id);
            if (@intFromPtr(wv) == 0) return null;
            const bounds = structMsg(NsRect, wv, "bounds");
            if (bounds.size.width <= 0 or bounds.size.height <= 0) return null;
            const rep: Id = msgRect(?Id, wv, "bitmapImageRepForCachingDisplayInRect:", bounds) orelse return null;
            msgRectId(void, wv, "cacheDisplayInRect:toBitmapImageRep:", bounds, rep);
            const empty: Id = msg0(Id, objc.cls("NSDictionary"), "dictionary");
            // NSBitmapImageFileTypePNG = 4
            const data: Id = objc.msgSend(*const fn (Id, Sel, c_ulong, Id) callconv(.c) ?Id)(
                rep,
                objc.sel("representationUsingType:properties:"),
                4,
                empty,
            ) orelse return null;
            const len: c_ulong = msg0(c_ulong, data, "length");
            const raw: ?*const anyopaque = msg0(?*const anyopaque, data, "bytes");
            if (raw == null or len == 0) return null;
            const bytes: []const u8 = @as([*]const u8, @ptrCast(raw.?))[0..@intCast(len)];
            return self.alloc.dupe(u8, bytes) catch null;
        }

        /// 捕获 WebView 当前窗口内容为 PNG（base64）→ `webviewCdp {rid,ok,result:{data}}`。
        /// 失败一律走 `webviewCdp {rid,ok:false,error}`，不伪装成功。
        fn capturePng(self: *Self, window_id: u32, rid: i64) void {
            const bytes = self.capturePngBytes(window_id) orelse
                return self.cdpFail(window_id, rid, "SnapshotUnavailable");
            defer self.alloc.free(bytes);
            const b64 = net.base64Alloc(self.alloc, bytes) catch return self.cdpFail(window_id, rid, "OutOfMemory");
            defer self.alloc.free(b64);
            const payload = std.fmt.allocPrint(
                self.alloc,
                "{{\"rid\":{d},\"ok\":true,\"result\":{{\"data\":\"{s}\"}}}}",
                .{ rid, b64 },
            ) catch return self.cdpFail(window_id, rid, "OutOfMemory");
            defer self.alloc.free(payload);
            self.emitWindowEvent(window_id, "webviewCdp", payload);
        }

        /// v1.0.1-h：CLI 截图模式主循环——有界泵事件，等主窗口页面就绪 → settle 后抓图
        /// 落盘 → exit(0)；超时/抓图/写盘失败 exit(1)。
        fn shotLoop(self: *Self) void {
            const start = std.Io.Timestamp.now(fs_shared.sharedIo(), .real).toMilliseconds();
            const mode = objc.nsStringZ("kCFRunLoopDefaultMode");
            while (true) {
                {
                    const pool = objc.objc_autoreleasePoolPush();
                    defer objc.objc_autoreleasePoolPop(pool);
                    const until = objc.msgSend(*const fn (Class, Sel, f64) callconv(.c) Id)(
                        objc.cls("NSDate"),
                        objc.sel("dateWithTimeIntervalSinceNow:"),
                        0.05,
                    );
                    if (objc.msgSend(*const fn (Id, Sel, c_ulong, Id, Id, bool) callconv(.c) ?Id)(
                        self.app,
                        objc.sel("nextEventMatchingMask:untilDate:inMode:dequeue:"),
                        ~@as(c_ulong, 0),
                        until,
                        mode,
                        true,
                    )) |ev| {
                        _ = msg1(void, self.app, "sendEvent:", ev);
                    }
                }
                const now = std.Io.Timestamp.now(fs_shared.sharedIo(), .real).toMilliseconds();
                const elapsed = now - start;
                if (!self.page_loaded) {
                    if (elapsed > self.shot_timeout_ms) {
                        log.print("[shot] failed: timeout waiting for page load ({d}ms)", .{self.shot_timeout_ms});
                        std.process.exit(1);
                    }
                    continue;
                }
                if (!self.shot_started) {
                    self.shot_started = true;
                    self.shot_deadline = now + self.shot_settle_ms;
                    log.print("[shot] main navigated; capture in {d} ms", .{self.shot_settle_ms});
                    continue;
                }
                if (now >= self.shot_deadline) {
                    const out = self.shot_out orelse std.process.exit(1);
                    const bytes = self.capturePngBytes(0) orelse {
                        log.print("[shot] failed: capture returned no image", .{});
                        std.process.exit(1);
                    };
                    defer self.alloc.free(bytes);
                    std.Io.Dir.cwd().writeFile(fs_shared.sharedIo(), .{ .sub_path = out, .data = bytes }) catch |e| {
                        log.print("[shot] failed: write {s}: {s}", .{ out, @errorName(e) });
                        std.process.exit(1);
                    };
                    log.print("[shot] saved {s} ({d} bytes)", .{ out, bytes.len });
                    std.process.exit(0);
                }
                if (elapsed > self.shot_timeout_ms) {
                    log.print("[shot] failed: timeout after {d}ms", .{self.shot_timeout_ms});
                    std.process.exit(1);
                }
            }
        }

        fn cdpFail(self: *Self, window_id: u32, rid: i64, message: []const u8) void {
            const payload = std.fmt.allocPrint(
                self.alloc,
                "{{\"rid\":{d},\"ok\":false,\"error\":\"{s}\"}}",
                .{ rid, message },
            ) catch return;
            defer self.alloc.free(payload);
            self.emitWindowEvent(window_id, "webviewCdp", payload);
        }

        fn context(self: *Self, alloc: std.mem.Allocator, window_id: u32) ipc.Context {
            return .{
                .allocator = alloc,
                .msg_allocator = self.alloc,
                .backend = @ptrCast(self),
                .window_id = window_id,
                .commands_metadata_json = bindings.commandMetadataJson(config.commands, config.events),
                .emit_fn = emitEntry,
                .quit_fn = quitEntry,
                .window_fn = windowEntry,
                .window_query_fn = windowQueryEntry,
                .spawn_window_fn = spawnWindowEntry,
                .clipboard_write_fn = clipWriteEntry,
                .clipboard_read_fn = clipReadEntry,
                .dialog_fn = dialogEntry,
                .notify_fn = notifyEntry,
                .webview_request_fn = webviewRequestEntry,
                // v1.0.1-i：二进制 IPC（帧化 evaluate 通道；Windows 为 SharedBuffer）
                .post_binary_fn = postBinaryEntry,
                // v0.10.7：window.zilt.eval（结果经 __zilt.macosEvalResult 回传）
                .eval_async_fn = evalAsyncEntry,
                .system_fn = systemEntry,
                // v0.7.6：进程外插件路由（plugin.method → tools/call）
                .plugin_fn = pluginRouteEntry,
                // v0.7.7：window.zilt.plugins.status() / restart()
                .plugins_key_fn = pluginsApiEntry,
            };
        }

        /// v1.0.1-i：二进制 IPC 发送——载荷编码为 ZBF1 帧，逐帧 base64 后排队到主线程
        /// `drain` 用 `window.__ziltBinaryFrame(ad, b64)` 投递（script-message 回调内直接
        /// evaluate 会被丢弃，统一经 performSelectorOnMainThread 延后）。
        fn postBinaryEntry(backend: *anyopaque, window_id: u32, bytes: []const u8, additional_json: []const u8) anyerror!void {
            const self: *Self = @ptrCast(@alignCast(backend));
            var encoded = try binary_frame.encodeAll(self.alloc, bytes);
            defer encoded.deinit(self.alloc);
            var appended: usize = 0;
            errdefer {
                lockSpin(&self.out_mutex);
                while (appended > 0) : (appended -= 1) {
                    const it = self.bin_queue.pop() orelse break;
                    self.alloc.free(it.script);
                }
                self.out_mutex.unlock();
            }
            for (encoded.frames) |frame| {
                const b64 = try net.base64Alloc(self.alloc, frame);
                defer self.alloc.free(b64);
                const script = try std.fmt.allocPrint(self.alloc, "window.__ziltBinaryFrame({s}, '{s}')", .{ additional_json, b64 });
                lockSpin(&self.out_mutex);
                self.bin_queue.append(self.alloc, .{ .window_id = window_id, .script = script }) catch {
                    self.out_mutex.unlock();
                    self.alloc.free(script);
                    return error.OutOfMemory;
                };
                self.out_mutex.unlock();
                appended += 1;
            }
            _ = objc.msgSend(*const fn (Id, Sel, Sel, ?Id, bool) callconv(.c) void)(
                mainQueueObject(),
                objc.sel("performSelectorOnMainThread:withObject:waitUntilDone:"),
                objc.sel("drain:"),
                @as(?Id, null),
                false,
            );
            log.print("[binipc] queued {d} bytes in {d} frame(s) (additional={s})", .{ bytes.len, encoded.frames.len, additional_json });
        }

        fn deliver(self: *Self, window_id: u32, json: []const u8) void {
            lockSpin(&self.out_mutex);
            const copy = self.alloc.dupe(u8, json) catch {
                self.out_mutex.unlock();
                return;
            };
            self.out_queue.append(self.alloc, .{ .window_id = window_id, .json = copy }) catch {
                self.out_mutex.unlock();
                self.alloc.free(copy);
                return;
            };
            self.out_mutex.unlock();

            if (isMainThread()) {
                self.drain();
            } else {
                // 无 block 依赖的 marshal：performSelectorOnMainThread
                _ = objc.msgSend(*const fn (Id, Sel, Sel, ?Id, bool) callconv(.c) void)(
                    mainQueueObject(),
                    objc.sel("performSelectorOnMainThread:withObject:waitUntilDone:"),
                    objc.sel("drain:"),
                    @as(?Id, null),
                    false,
                );
            }
        }

        /// 主线程：把队列里的消息逐条投给页面。
        fn drain(self: *Self) void {
            // v0.10.6：回收已结束的 ws 连接（join 必须在主线程/非 reader 线程做）
            self.reapWs();
            while (true) {
                lockSpin(&self.out_mutex);
                const item = if (self.out_queue.items.len > 0)
                    self.out_queue.orderedRemove(0)
                else
                    null;
                self.out_mutex.unlock();
                const it = item orelse break;
                defer self.alloc.free(it.json);
                const script = std.fmt.allocPrint(self.alloc, "window.__ziltDeliver({s})", .{it.json}) catch continue;
                defer self.alloc.free(script);
                self.evalScript(self.webviewFor(it.window_id), script);
            }
            // v1.0.1-i：二进制帧脚本（与事件同一主线程泵，帧序由队列保序）
            while (true) {
                lockSpin(&self.out_mutex);
                const bitem = if (self.bin_queue.items.len > 0) self.bin_queue.orderedRemove(0) else null;
                self.out_mutex.unlock();
                const bit = bitem orelse break;
                defer self.alloc.free(bit.script);
                self.evalScript(self.webviewFor(bit.window_id), bit.script);
            }
        }

        fn evalScript(_: *Self, wv: Id, script: []const u8) void {
            _ = objc.msgSend(*const fn (Id, Sel, Id, ?*const anyopaque) callconv(.c) void)(
                wv,
                objc.sel("evaluateJavaScript:completionHandler:"),
                objc.nsString(script.ptr, script.len),
                null,
            );
        }

        fn reject(self: *Self, window_id: u32, id: u64, err_name: []const u8) void {
            const resp = ipc.encodeReject(self.alloc, id, err_name) catch return;
            defer self.alloc.free(resp);
            self.deliver(window_id, resp);
        }

        // ------------------------------------------------------------------
        // ------------------------------------------------------------------
        // v0.4.5 窗口控制：window_fn / window_query_fn（本期单窗口 id 0）
        //   坐标语义对齐 Windows/Linux：对外 x/y 用左上原点，内部换算 Cocoa 左下原点；
        //   非主屏坐标按主屏高度换算（多屏精确换算随 v0.4.6）。
        // ------------------------------------------------------------------
        const Size = extern struct { w: f64, h: f64 };
        const Pt = extern struct { x: f64, y: f64 };
        const NSRect = extern struct { origin: Pt, size: Size };

        /// NSWindowStyleMask* / NSWindowCollectionBehavior*（AppKit 公开常量）
        const mask_titled: c_ulong = 1 << 0;
        const mask_closable: c_ulong = 1 << 1;
        const mask_miniaturizable: c_ulong = 1 << 2;
        const mask_fullscreen: c_ulong = 1 << 14;
        const mask_resizable: c_ulong = 1 << 3;
        const collection_can_join_all_spaces: c_ulong = 1 << 0;
        /// NSWindowAbove（addChildWindow:ordered:）
        const window_above: c_long = 1;
        /// NSWindowCloseButton / MiniaturizeButton / ZoomButton
        const button_close: c_long = 0;
        const button_miniaturize: c_long = 1;
        const button_zoom: c_long = 2;

        fn frameOf(win: Id) NSRect {
            return structMsg(NSRect, win, "frame");
        }

        fn styleMaskOf(win: Id) c_ulong {
            return objc.msgSend(*const fn (Id, Sel) callconv(.c) c_ulong)(win, objc.sel("styleMask"));
        }

        fn setStyleMask(win: Id, mask: c_ulong) void {
            _ = objc.msgSend(*const fn (Id, Sel, c_ulong) callconv(.c) void)(win, objc.sel("setStyleMask:"), mask);
        }

        fn setFrame(win: Id, rect: NSRect) void {
            _ = objc.msgSend(*const fn (Id, Sel, NSRect, bool) callconv(.c) void)(win, objc.sel("setFrame:display:"), rect, true);
        }

        fn screenAtIndex(idx: u32) ?Id {
            const screens = msg0(?Id, objc.cls("NSScreen"), "screens") orelse return null;
            const count: c_ulong = msg0(c_ulong, screens, "count");
            if (@as(c_ulong, idx) >= count) return null;
            return msg1(?Id, screens, "objectAtIndex:", @as(c_ulong, idx));
        }

        fn savedPtr(self: *Self, window_id: u32) ?*SavedFrame {
            if (window_id == 0) return &self.primary_saved;
            for (self.wins.items) |*it| {
                if (it.id == window_id) return &it.saved;
            }
            return null;
        }

        fn hideStandardButton(win: Id, which: c_long, hidden: bool) void {
            const b = msg1(?Id, win, "standardWindowButton:", which) orelse return;
            _ = msg1(void, b, "setHidden:", hidden);
        }

        /// CursorKind → NSCursor 类方法。macOS 没有 wait/help/斜向缩放光标，
        /// 分别退化为 arrow / contextualMenu / crosshair，并在调用侧如实返回。
        fn setCursor(kind: ipc.CursorKind) bool {
            const name: [*:0]const u8 = switch (kind) {
                .arrow, .default, .up_arrow => "arrowCursor",
                .ibeam => "IBeamCursor",
                .crosshair, .size_nwse, .size_nesw => "crosshairCursor",
                .hand => "pointingHandCursor",
                .wait => "arrowCursor",
                .help => "contextualMenuCursor",
                .not_allowed => "operationNotAllowedCursor",
                .size_ns => "resizeUpDownCursor",
                .size_ew => "resizeLeftRightCursor",
                .move => "openHandCursor",
            };
            const cur = msg0(?Id, objc.cls("NSCursor"), name) orelse return false;
            msg0(void, cur, "set");
            return true;
        }

        fn contentSize(win: Id) Size {
            const cv = msg0(?Id, win, "contentView") orelse return .{ .w = 0, .h = 0 };
            return structMsg(NSRect, cv, "bounds").size;
        }

        /// 主屏高度（Cocoa 原点在左下）——把对外「左上原点」语义换算过去
        fn screenHeight() f64 {
            const scr = msg0(?Id, objc.cls("NSScreen"), "mainScreen") orelse return 0;
            return structMsg(NSRect, scr, "frame").size.h;
        }

        fn windowEntry(backend: *anyopaque, window_id: u32, cmd: ipc.WindowCmd) bool {
            const self: *Self = @ptrCast(@alignCast(backend));
            return self.applyWindowCmd(window_id, cmd);
        }

        fn applyWindowCmd(self: *Self, window_id: u32, cmd: ipc.WindowCmd) bool {
            const win = self.targetWindow(window_id) orelse return false;
            switch (cmd) {
                .start_dragging => {
                    // 自定义标题栏：runtime_js 命中 data-zilt-drag-region 后调 startDragging
                    const ev = msg0(?Id, objc.cls("NSApplication"), "currentEvent") orelse return false;
                    if (msg0(c_ulong, ev, "type") != 1) return false; // 1 = leftMouseDown
                    _ = msg1(void, win, "performWindowDragWithEvent:", ev);
                    return true;
                },
                .set_title => |t| {
                    _ = msg1(void, win, "setTitle:", objc.nsString(t.ptr, t.len));
                    return true;
                },
                .minimize => {
                    _ = msg1(void, win, "miniaturize:", @as(?Id, null));
                    return true;
                },
                .maximize => {
                    if (!msg0(bool, win, "isZoomed")) _ = msg1(void, win, "zoom:", @as(?Id, null));
                    return true;
                },
                .restore => {
                    if (msg0(bool, win, "isMiniaturized")) _ = msg1(void, win, "deminiaturize:", @as(?Id, null));
                    if (msg0(bool, win, "isZoomed")) _ = msg1(void, win, "zoom:", @as(?Id, null));
                    return true;
                },
                .fullscreen => |want| {
                    const cur = (styleMaskOf(win) & mask_fullscreen) != 0;
                    if (cur != want) _ = msg1(void, win, "toggleFullScreen:", @as(?Id, null));
                    return true;
                },
                .size => |sz| {
                    _ = objc.msgSend(*const fn (Id, Sel, Size) callconv(.c) void)(win, objc.sel("setContentSize:"), .{
                        .w = @floatFromInt(sz.width),
                        .h = @floatFromInt(sz.height),
                    });
                    return true;
                },
                .position => |p| {
                    const f = frameOf(win);
                    // 左上原点 y → Cocoa 左下原点
                    const y = screenHeight() - @as(f64, @floatFromInt(p.y)) - f.size.h;
                    _ = objc.msgSend(*const fn (Id, Sel, Pt) callconv(.c) void)(win, objc.sel("setFrameTopLeftPoint:"), .{
                        .x = @floatFromInt(p.x),
                        .y = y,
                    });
                    return true;
                },
                .show, .focus => {
                    _ = msg1(void, win, "makeKeyAndOrderFront:", @as(?Id, null));
                    _ = msg1(void, self.app, "activateIgnoringOtherApps:", true);
                    return true;
                },
                .hide => {
                    _ = msg1(void, win, "orderOut:", @as(?Id, null));
                    return true;
                },
                .close => {
                    _ = msg0(void, win, "close");
                    return true;
                },
                .always_on_top => |on| {
                    // NSFloatingWindowLevel=3 / NSNormalWindowLevel=0
                    _ = msg1(void, win, "setLevel:", @as(c_long, if (on) 3 else 0));
                    return true;
                },
                .limits => |lim| {
                    const mn = objc.msgSend(*const fn (Id, Sel) callconv(.c) Size)(win, objc.sel("contentMinSize"));
                    const mx = objc.msgSend(*const fn (Id, Sel) callconv(.c) Size)(win, objc.sel("contentMaxSize"));
                    _ = objc.msgSend(*const fn (Id, Sel, Size) callconv(.c) void)(win, objc.sel("setContentMinSize:"), .{
                        .w = if (lim.min_width) |v| @floatFromInt(v) else mn.w,
                        .h = if (lim.min_height) |v| @floatFromInt(v) else mn.h,
                    });
                    _ = objc.msgSend(*const fn (Id, Sel, Size) callconv(.c) void)(win, objc.sel("setContentMaxSize:"), .{
                        .w = if (lim.max_width) |v| @floatFromInt(v) else mx.w,
                        .h = if (lim.max_height) |v| @floatFromInt(v) else mx.h,
                    });
                    return true;
                },
                .state => return true, // 查询走 window_query_fn
                // ---- v0.10.7：补齐此前落到 else 的窗口命令 ----
                .skip_taskbar => {
                    // macOS 无 per-window taskbar；隐藏 Dock 是 app 级 activationPolicy，
                    // 多窗口下会连坐，语义不等价 → 如实返回 false。
                    log.print("[macos] skip_taskbar: no per-window equivalent", .{});
                    return false;
                },
                .cursor => |kind| return setCursor(kind),
                .cursor_visible => |visible| {
                    if (visible) msg0(void, objc.cls("NSCursor"), "unhide") else msg0(void, objc.cls("NSCursor"), "hide");
                    return true;
                },
                .cursor_grab => {
                    log.print("[macos] cursor_grab: CGAssociateMouseAndMouseCursorPosition 未链接", .{});
                    return false;
                },
                .cursor_position => {
                    log.print("[macos] cursor_position: CGWarpMouseCursorPosition 未链接", .{});
                    return false;
                },
                .ignore_cursor => |ignore| {
                    _ = msg1(void, win, "setIgnoresMouseEvents:", ignore);
                    return true;
                },
                .content_protected => |on| {
                    // NSWindowSharingNone=0 / ReadOnly=1
                    _ = objc.msgSend(*const fn (Id, Sel, c_ulong) callconv(.c) void)(win, objc.sel("setSharingType:"), if (on) 0 else 1);
                    return true;
                },
                .shadow => |on| {
                    _ = msg1(void, win, "setHasShadow:", on);
                    return true;
                },
                .always_on_bottom => |on| {
                    _ = msg1(void, win, "setLevel:", @as(c_long, if (on) -1 else 0));
                    return true;
                },
                .focusable => {
                    log.print("[macos] focusable: NSWindow 无 canBecomeKey setter", .{});
                    return false;
                },
                .enabled => {
                    log.print("[macos] enabled: NSWindow 无 enabled setter", .{});
                    return false;
                },
                .theme => |t| {
                    if (t.dark) |dark| {
                        const name: [*:0]const u8 = if (dark) "NSAppearanceNameDarkAqua" else "NSAppearanceNameAqua";
                        const appearance = msg1(?Id, objc.cls("NSAppearance"), "appearanceNamed:", objc.nsStringZ(name));
                        _ = msg1(void, win, "setAppearance:", appearance);
                    } else {
                        _ = msg1(void, win, "setAppearance:", @as(?Id, null));
                    }
                    return true;
                },
                .fullscreen_monitor => |idx| {
                    const scr = screenAtIndex(idx) orelse return false;
                    setFrame(win, structMsg(NSRect, scr, "visibleFrame"));
                    if ((styleMaskOf(win) & mask_fullscreen) == 0) _ = msg1(void, win, "toggleFullScreen:", @as(?Id, null));
                    return true;
                },
                .icon => {
                    log.print("[macos] icon: NSWindow 无 per-window icon", .{});
                    return false;
                },
                .resize_dragging => |edge| {
                    // v1.0.1-d：主线程鼠标跟踪循环（nextEventMatchingMask 消费拖动/抬起）
                    return self.startResizeDragging(win, edge);
                },
                .simple_fullscreen => |on| {
                    const saved = self.savedPtr(window_id) orelse return false;
                    if (on) {
                        if (saved.mask == null) {
                            const f = frameOf(win);
                            saved.* = .{
                                .mask = styleMaskOf(win),
                                .x = f.origin.x,
                                .y = f.origin.y,
                                .w = f.size.w,
                                .h = f.size.h,
                            };
                            setStyleMask(win, 0);
                            const scr = msg0(?Id, objc.cls("NSScreen"), "mainScreen") orelse return false;
                            setFrame(win, structMsg(NSRect, scr, "frame"));
                            // HideDock(1<<1) | HideMenuBar(1<<2)
                            _ = msg1(void, self.app, "setPresentationOptions:", @as(c_ulong, (1 << 1) | (1 << 2)));
                        }
                    } else if (saved.mask) |mask| {
                        setStyleMask(win, mask);
                        setFrame(win, .{
                            .origin = .{ .x = saved.x, .y = saved.y },
                            .size = .{ .w = saved.w, .h = saved.h },
                        });
                        _ = msg1(void, self.app, "setPresentationOptions:", @as(c_ulong, 0));
                        saved.* = .{};
                    }
                    return true;
                },
                .button_state => |bs| {
                    if (bs.closable) |v| hideStandardButton(win, button_close, !v);
                    if (bs.minimizable) |v| hideStandardButton(win, button_miniaturize, !v);
                    if (bs.maximizable) |v| hideStandardButton(win, button_zoom, !v);
                    return true;
                },
                .move_debounce => |ms| {
                    self.move_debounce_ms = ms;
                    return true;
                },
                .center => {
                    msg0(void, win, "center");
                    return true;
                },
                .toggle_maximize => {
                    _ = msg1(void, win, "zoom:", @as(?Id, null));
                    return true;
                },
                .resizable => |on| {
                    const mask = styleMaskOf(win);
                    setStyleMask(win, if (on) mask | mask_resizable else mask & ~mask_resizable);
                    return true;
                },
                .decorated => |on| {
                    const mask = styleMaskOf(win);
                    const bits = mask_titled | mask_closable | mask_miniaturizable;
                    setStyleMask(win, if (on) mask | bits else mask & ~bits);
                    return true;
                },
                .destroy_win => {
                    _ = msg0(void, win, "close");
                    return true;
                },
                .set_screen => |idx| {
                    const scr = screenAtIndex(idx) orelse return false;
                    const vf = structMsg(NSRect, scr, "visibleFrame");
                    const f = frameOf(win);
                    setFrame(win, .{
                        .origin = .{
                            .x = vf.origin.x + (vf.size.w - f.size.w) / 2,
                            .y = vf.origin.y + (vf.size.h - f.size.h) / 2,
                        },
                        .size = f.size,
                    });
                    return true;
                },
                .list => return true, // 查询走 window_query_fn(WINDOW_LIST_ALL)
                .visible_on_all_workspaces => |on| {
                    const cb = msg0(c_ulong, win, "collectionBehavior");
                    const next = if (on) cb | collection_can_join_all_spaces else cb & ~collection_can_join_all_spaces;
                    _ = objc.msgSend(*const fn (Id, Sel, c_ulong) callconv(.c) void)(win, objc.sel("setCollectionBehavior:"), next);
                    return true;
                },
                .reparent => |parent_id| {
                    if (parent_id == 0) {
                        const parent = msg0(?Id, win, "parentWindow");
                        if (parent) |p| msg1(void, p, "removeChildWindow:", win);
                        return true;
                    }
                    const parent_win = self.targetWindow(parent_id) orelse return false;
                    _ = objc.msgSend(*const fn (Id, Sel, Id, c_long) callconv(.c) void)(parent_win, objc.sel("addChildWindow:ordered:"), win, window_above);
                    return true;
                },
            }
        }

        /// NSWindow 的 contentMaxSize 默认是极大的值（近乎 FLT_MAX）——直接
        /// @intFromFloat 会触发 “integer part of floating point value out of bounds”
        /// （CI 45029055532 实测）。统一做有限性 + 边界钳制。
        fn dimToU32(v: f64) u32 {
            if (!std.math.isFinite(v) or v <= 0) return 0;
            const r = @round(v);
            if (r >= 4_000_000_000.0) return 4_000_000_000;
            return @intFromFloat(r);
        }

        fn toI32(v: f64) i32 {
            if (!std.math.isFinite(v)) return 0;
            const r = @round(v);
            if (r >= 2_000_000_000.0) return 2_000_000_000;
            if (r <= -2_000_000_000.0) return -2_000_000_000;
            return @intFromFloat(r);
        }

        /// 单个窗口的状态 JSON（字段名与 Windows/Linux 对齐；macOS 无对等项的显式标记）
        fn windowJson(self: *Self, id: u32, win: Id, alloc: std.mem.Allocator) ?[]u8 {
            const f = frameOf(win);
            const cs = contentSize(win);
            const mn = objc.msgSend(*const fn (Id, Sel) callconv(.c) Size)(win, objc.sel("contentMinSize"));
            const mx = objc.msgSend(*const fn (Id, Sel) callconv(.c) Size)(win, objc.sel("contentMaxSize"));
            const mask = styleMaskOf(win);
            const x: i32 = toI32(f.origin.x);
            const y: i32 = toI32(screenHeight() - (f.origin.y + f.size.h));
            return std.fmt.allocPrint(alloc,
                \\{{"id":{d},"x":{d},"y":{d},"width":{d},"height":{d},"visible":{s},"focused":{s},"zoomed":{s},"iconic":{s},"fullscreen":{s},"always_on_top":{s},"resizable":{s},"decorated":{s},"min_width":{d},"min_height":{d},"max_width":{d},"max_height":{d},"child_webviews":{d}}}
            , .{
                id,
                x,
                y,
                dimToU32(cs.w),
                dimToU32(cs.h),
                boolStr(msg0(bool, win, "isVisible")),
                boolStr(msg0(bool, win, "isKeyWindow")),
                boolStr(msg0(bool, win, "isZoomed")),
                boolStr(msg0(bool, win, "isMiniaturized")),
                boolStr((mask & mask_fullscreen) != 0),
                boolStr(msg0(c_long, win, "level") > 0),
                boolStr((mask & mask_resizable) != 0),
                boolStr((mask & mask_titled) != 0),
                dimToU32(mn.w),
                dimToU32(mn.h),
                dimToU32(mx.w),
                dimToU32(mx.h),
                self.childCount(id),
            }) catch null;
        }

        /// 窗口状态查询：具体 id → 单对象；WINDOW_LIST_ALL → 全部存活窗口数组。
        fn windowQueryEntry(backend: *anyopaque, window_id: u32, alloc: std.mem.Allocator) ?[]u8 {
            const self: *Self = @ptrCast(@alignCast(backend));
            if (window_id == ipc.WINDOW_LIST_ALL) {
                var out: std.ArrayListUnmanaged(u8) = .empty;
                errdefer out.deinit(alloc);
                out.append(alloc, '[') catch return null;
                var first = true;
                if (self.window_ready) {
                    if (self.windowJson(0, self.window, alloc)) |js| {
                        defer alloc.free(js);
                        if (!first) out.append(alloc, ',') catch return null;
                        out.appendSlice(alloc, js) catch return null;
                        first = false;
                    }
                }
                for (self.wins.items) |it| {
                    if (self.windowJson(it.id, it.win, alloc)) |js| {
                        defer alloc.free(js);
                        if (!first) out.append(alloc, ',') catch return null;
                        out.appendSlice(alloc, js) catch return null;
                        first = false;
                    }
                }
                out.append(alloc, ']') catch return null;
                return out.toOwnedSlice(alloc) catch null;
            }
            const win = self.targetWindow(window_id) orelse return null;
            return self.windowJson(if (window_id == 0) 0 else window_id, win, alloc);
        }

        /// 冒烟探针：真开一个副窗口，验证 wins 表 / spawn_window_fn 链路
        fn runSpawnProbe(self: *Self) bool {
            const before = self.wins.items.len;
            const id = spawnWindowEntry(@ptrCast(self), .{
                .title = "Zilt Secondary",
                .width = 480,
                .height = 360,
            }) catch null;
            const ok = id != null and self.wins.items.len == before + 1;
            log.print("[macos] window spawn ok={s} id={d} count={d}", .{
                boolStr(ok),
                id orelse 0,
                self.wins.items.len,
            });
            return ok;
        }

        fn resultOk(r: system_api.Result) bool {
            return switch (r) {
                .ok => |b| b,
                else => false,
            };
        }

        /// v1.0.1-e 冒烟：子 webview 全链路（create/list/setBounds/focus/setUserAgent/remove）
        fn probeChildWebview(self: *Self) bool {
            const before = self.children.items.len;
            const created = self.runWebviewsOp(0, .{ .create = .{
                .x = 10,
                .y = 20,
                .width = 160,
                .height = 90,
                .partition = "probe-child",
                .user_agent = "ZiltProbe/1.0",
            } }, self.alloc) catch return false;
            const created_json: []const u8 = switch (created) {
                .json => |j| j,
                else => return false,
            };
            defer switch (created) {
                .json => |j| self.alloc.free(j),
                else => {},
            };
            var parsed = std.json.parseFromSlice(std.json.Value, self.alloc, created_json, .{}) catch return false;
            defer parsed.deinit();
            const obj = switch (parsed.value) {
                .object => |o| o,
                else => return false,
            };
            const id_val = obj.get("id") orelse return false;
            if (id_val != .integer) return false;
            const cid = id_val.integer;
            var ok = self.children.items.len == before + 1;
            ok = ok and std.mem.indexOf(u8, created_json, "\"partition\":\"probe-child\"") != null;

            // setBounds（左上坐标 → AppKit 底左换算）
            const sb = self.runWebviewsOp(0, .{ .set_bounds = .{ .id = cid, .x = 30, .y = 40, .width = 200, .height = 100 } }, self.alloc) catch null;
            if (sb) |r| ok = ok and resultOk(r) else ok = false;
            if (self.childById(cid)) |cv| {
                const fr = frameOf(cv.webview);
                const parent_h = boundsOf(self.webview).size.h;
                const expect_y = parent_h - 40.0 - 100.0;
                ok = ok and @abs(fr.origin.y - expect_y) < 1.0 and toI32(fr.size.w) == 200 and toI32(fr.size.h) == 100;
            } else ok = false;

            const fo = self.runWebviewsOp(0, .{ .focus = cid }, self.alloc) catch null;
            if (fo) |r| ok = ok and resultOk(r) else ok = false;

            var list_ok = false;
            const lst = self.runWebviewsOp(0, .list, self.alloc) catch null;
            if (lst) |r| switch (r) {
                .json => |j| {
                    defer self.alloc.free(j);
                    list_ok = std.mem.indexOf(u8, j, "ZiltProbe/1.0") != null and
                        std.mem.indexOf(u8, j, "probe-child") != null;
                },
                else => {},
            };
            ok = ok and list_ok;

            if (self.windowJson(0, self.window, self.alloc)) |wj| {
                defer self.alloc.free(wj);
                ok = ok and std.mem.indexOf(u8, wj, "\"child_webviews\":1") != null;
            } else ok = false;

            const ua = self.runWebviewsOp(0, .{ .set_user_agent = .{ .id = cid, .user_agent = "ZiltProbe/2.0" } }, self.alloc) catch null;
            if (ua) |r| ok = ok and resultOk(r) else ok = false;

            const rm = self.runWebviewsOp(0, .{ .remove = cid }, self.alloc) catch null;
            if (rm) |r| ok = ok and resultOk(r) else ok = false;
            ok = ok and self.children.items.len == before;
            return ok;
        }

        /// v1.0.1-e 冒烟：窗口形状 mask（1x1 PNG → NSImage/CGImage → CALayer mask）
        fn probeWindowMask(self: *Self) bool {
            const tmp = std.c.getenv("TMPDIR") orelse "/tmp";
            const path = std.fmt.allocPrint(self.alloc, "{s}zilt-probe-mask.png", .{std.mem.span(tmp)}) catch return false;
            defer self.alloc.free(path);
            const png_bytes = [_]u8{
                0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a,
                0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
                0x08, 0x06, 0x00, 0x00, 0x00, 0x1f, 0x15, 0xc4, 0x89, 0x00, 0x00, 0x00, 0x0a, 0x49, 0x44, 0x41,
                0x54, 0x78, 0x9c, 0x63, 0x00, 0x01, 0x00, 0x00, 0x05, 0x00, 0x01, 0x0d, 0x0a, 0x2d, 0xb4, 0x00,
                0x00, 0x00, 0x00, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82,
            };
            const data = objc.nsData(&png_bytes, png_bytes.len);
            _ = objc.msgSend(*const fn (Id, Sel, Id, bool) callconv(.c) bool)(
                data, objc.sel("writeToFile:atomically:"), objc.nsString(path.ptr, path.len), true,
            );
            const before = self.wins.items.len;
            const id = spawnWindowEntry(@ptrCast(self), .{
                .title = "Zilt Mask Probe",
                .width = 200,
                .height = 120,
                .mask = path,
            }) catch null;
            if (id == null or self.wins.items.len != before + 1) return false;
            for (self.wins.items) |it| {
                if (it.id != id.?) continue;
                const layer = msg0(?Id, it.webview, "layer") orelse return false;
                const mask = msg0(?Id, layer, "mask");
                const not_opaque = !msg0(bool, it.win, "isOpaque");
                log.print("[macos] window mask probe id={d} mask_layer={s} window_not_opaque={s}", .{
                    it.id, boolStr(it.mask_layer != null and mask != null), boolStr(not_opaque),
                });
                return it.mask_layer != null and mask != null and not_opaque;
            }
            return false;
        }

        /// v1.0.1-e 冒烟：托盘挂窗 / 数据分区与代理存储 / profile 清除 / 子 webview / mask
        fn runProfileProbe(self: *Self) bool {
            var ok = true;

            // 1) 托盘挂窗：主窗口 label="main" 切换可见性并恢复
            const vis_before = msg0(bool, self.window, "isVisible");
            const t1 = self.toggleWindowByLabel(self.main_label);
            const vis_after = msg0(bool, self.window, "isVisible");
            const t2 = self.toggleWindowByLabel(self.main_label);
            const vis_restored = msg0(bool, self.window, "isVisible");
            const tray_attach_ok = t1 != null and t2 != null and vis_after != vis_before and vis_restored == vis_before;
            log.print("[macos] tray attach ok={s} before={s} after={s} restored={s}", .{
                boolStr(tray_attach_ok), boolStr(vis_before), boolStr(vis_after), boolStr(vis_restored),
            });
            ok = ok and tray_attach_ok;

            // 2) 数据存储隔离：partition / proxy 各自拿到独立的 WKWebsiteDataStore
            const p_store = self.dataStoreForIdentifier(profile.partitionUuid(config.app_id, "probe"), "probe");
            const x_store = self.dataStoreForIdentifier(profile.proxyUuid("127.0.0.1:7890"), "probe-proxy");
            const default_store = msg0(Id, objc.cls("WKWebsiteDataStore"), "defaultDataStore");
            const ds_ok = p_store != null and x_store != null and
                @intFromPtr(p_store.?) != @intFromPtr(x_store.?) and
                @intFromPtr(p_store.?) != @intFromPtr(default_store);
            log.print("[macos] data partition ok={s} partitionStore={s} proxyStore={s}", .{
                boolStr(ds_ok), boolStr(p_store != null), boolStr(x_store != null),
            });
            ok = ok and ds_ok;

            // 3) 每窗代理：macOS 边界（Swift overlay API，无 ObjC 构造类）→ 仅记录，不断言成功
            //    （能力清单不登记 .per_window_proxy；独立 store 隔离已由 ds_ok 覆盖）
            const px_ok = if (x_store) |xs| self.applyStoreProxy(xs, "http://127.0.0.1:7890") else false;
            log.print("[macos] per-window proxy supported={s} (documented macOS boundary: WebKit Swift-overlay only)", .{boolStr(px_ok)});

            // 4) profile 删除（clearStorage partition）——调用不崩且返回 {}
            var clear_ok = false;
            if (self.webviewRequest(0, self.alloc, .{ .clear_storage = .{ .partition = "probe" } })) |r| {
                self.alloc.free(r);
                clear_ok = true;
            } else |_| {}
            log.print("[macos] profile clear ok={s}", .{boolStr(clear_ok)});
            ok = ok and clear_ok;

            // 5) 子 webview（create/list/setBounds/focus/setUserAgent/remove）
            const child_ok = self.probeChildWebview();
            log.print("[macos] child webview ok={s}", .{boolStr(child_ok)});
            ok = ok and child_ok;

            // 6) 窗口形状 mask（CALayer alpha mask）
            const mask_ok = self.probeWindowMask();
            log.print("[macos] window mask ok={s}", .{boolStr(mask_ok)});
            ok = ok and mask_ok;

            return ok;
        }

        /// v0.10.7：自定义协议冒烟——真开一个窗口导航到 json://localhost/probe，
        /// 由 Zig 侧 [proto] 日志断言 handler 被调用（iframe 对自定义 scheme 不可靠）。
        fn runProtocolProbe(self: *Self) bool {
            const id = spawnWindowEntry(@ptrCast(self), .{
                .title = "Zilt Proto",
                .width = 240,
                .height = 160,
                .url = "json://localhost/probe",
            }) catch null;
            const ok = id != null;
            log.print("[macos] protocol probe window id={d} ok={s}", .{ id orelse 0, boolStr(ok) });
            return ok;
        }

        /// 冒烟探针：窗口控制往返（尺寸 / 标题 / 置顶 / 状态查询）→ CI 硬断言
        fn runWindowOpsProbe(self: *Self) bool {
            var ok = self.applyWindowCmd(0, .{ .size = .{ .width = 640, .height = 480 } });
            ok = self.applyWindowCmd(0, .{ .set_title = "Zilt Smoke (v0.4.5)" }) and ok;
            ok = self.applyWindowCmd(0, .{ .always_on_top = true }) and ok;
            ok = self.applyWindowCmd(0, .{ .always_on_top = false }) and ok;
            const cs = contentSize(self.window);
            const size_ok = @abs(cs.w - 640.0) < 1.0 and @abs(cs.h - 480.0) < 1.0;
            var json_ok = false;
            if (windowQueryEntry(@ptrCast(self), 0, self.alloc)) |json| {
                json_ok = std.mem.indexOf(u8, json, "width") != null;
                self.alloc.free(json);
            }
            // 外观：styleMask 切 FullSizeContentView 再还原，断言位确实能读写
            const mask0 = styleMaskOf(self.window);
            _ = objc.msgSend(*const fn (Id, Sel, c_ulong) callconv(.c) void)(self.window, objc.sel("setStyleMask:"), mask0 | (1 << 15));
            const mask1 = styleMaskOf(self.window);
            _ = objc.msgSend(*const fn (Id, Sel, c_ulong) callconv(.c) void)(self.window, objc.sel("setStyleMask:"), mask0);
            const appearance_ok = (mask1 & (1 << 15)) != 0;
            log.print("[macos] appearance ok={s} mask={d}", .{ boolStr(appearance_ok), mask1 });

            // v0.10.7：新增窗口命令往返（resizable/decorated/center/theme/shadow/
            // buttonState/全空间/moveDebounce/list）。只选无破坏性的，事后还原。
            var win_cmds_ok = true;
            win_cmds_ok = self.applyWindowCmd(0, .{ .resizable = false }) and win_cmds_ok;
            win_cmds_ok = ((styleMaskOf(self.window) & mask_resizable) == 0) and win_cmds_ok;
            win_cmds_ok = self.applyWindowCmd(0, .{ .resizable = true }) and win_cmds_ok;
            win_cmds_ok = ((styleMaskOf(self.window) & mask_resizable) != 0) and win_cmds_ok;
            win_cmds_ok = self.applyWindowCmd(0, .{ .decorated = false }) and win_cmds_ok;
            win_cmds_ok = ((styleMaskOf(self.window) & mask_titled) == 0) and win_cmds_ok;
            win_cmds_ok = self.applyWindowCmd(0, .{ .decorated = true }) and win_cmds_ok;
            win_cmds_ok = ((styleMaskOf(self.window) & mask_titled) != 0) and win_cmds_ok;
            win_cmds_ok = self.applyWindowCmd(0, .{ .center = {} }) and win_cmds_ok;
            win_cmds_ok = self.applyWindowCmd(0, .{ .theme = .{ .dark = true } }) and win_cmds_ok;
            win_cmds_ok = self.applyWindowCmd(0, .{ .theme = .{} }) and win_cmds_ok;
            win_cmds_ok = self.applyWindowCmd(0, .{ .shadow = true }) and win_cmds_ok;
            win_cmds_ok = self.applyWindowCmd(0, .{ .visible_on_all_workspaces = true }) and win_cmds_ok;
            win_cmds_ok = self.applyWindowCmd(0, .{ .visible_on_all_workspaces = false }) and win_cmds_ok;
            win_cmds_ok = self.applyWindowCmd(0, .{ .move_debounce = 4 }) and win_cmds_ok;
            win_cmds_ok = self.applyWindowCmd(0, .{ .move_debounce = 0 }) and win_cmds_ok;
            win_cmds_ok = self.applyWindowCmd(0, .{ .button_state = .{ .closable = false, .minimizable = null, .maximizable = null } }) and win_cmds_ok;
            if (msg1(?Id, self.window, "standardWindowButton:", button_close)) |b| {
                win_cmds_ok = msg0(bool, b, "isHidden") and win_cmds_ok;
            } else win_cmds_ok = false;
            win_cmds_ok = self.applyWindowCmd(0, .{ .button_state = .{ .closable = true, .minimizable = null, .maximizable = null } }) and win_cmds_ok;
            if (msg1(?Id, self.window, "standardWindowButton:", button_close)) |b| {
                win_cmds_ok = !msg0(bool, b, "isHidden") and win_cmds_ok;
            } else win_cmds_ok = false;
            if (windowQueryEntry(@ptrCast(self), ipc.WINDOW_LIST_ALL, self.alloc)) |js| {
                win_cmds_ok = win_cmds_ok and js.len > 2 and js[0] == '[' and std.mem.indexOf(u8, js, "\"id\":0") != null;
                self.alloc.free(js);
            } else win_cmds_ok = false;
            log.print("[macos] window cmds ok={s}", .{boolStr(win_cmds_ok)});

            _ = self.applyWindowCmd(0, .{ .position = .{ .x = 300, .y = 320 } });
            _ = self.applyWindowCmd(0, .{ .size = .{ .width = 620, .height = 460 } });
            self.pumpFor(0.2);
            const orig_dark = self.isDarkAppearance();
            self.setDarkAppearance(true);
            const dark_ok = self.isDarkAppearance();
            self.setDarkAppearance(false);
            const light_ok = !self.isDarkAppearance();
            self.setDarkAppearance(orig_dark);
            const theme_ok = dark_ok and light_ok;
            log.print("[macos] theme ok={s} dark={s} light={s}", .{
                boolStr(theme_ok), boolStr(dark_ok), boolStr(light_ok),
            });

            const app = msg0(Id, objc.cls("NSApplication"), "sharedApplication");
            const tile = msg0(Id, app, "dockTile");
            _ = msg1(void, tile, "setBadgeLabel:", objc.nsStringZ("3"));
            var dock_ok = false;
            if (msg0(?Id, tile, "badgeLabel")) |b| {
                if (msg0(?[*:0]const u8, b, "UTF8String")) |cstr| {
                    dock_ok = std.mem.eql(u8, std.mem.span(cstr), "3");
                }
            }
            _ = msg1(void, tile, "setBadgeLabel:", @as(?Id, null));
            log.print("[macos] dock ok={s}", .{boolStr(dock_ok)});

            const vib_mat: c_long = if (self.vibrancy_view) |vv| msg0(c_long, vv, "material") else -1;
            const vibrancy_ok = self.vibrancy_view != null and vib_mat == 7;
            log.print("[macos] vibrancy ok={s} material={d}", .{ boolStr(vibrancy_ok), vib_mat });

            const saved_ok = self.saveWindowState();
            var state_ok = false;
            if (self.loadWindowState()) |v| {
                const f = frameOf(self.window);
                state_ok = saved_ok and v[2] == toI32(f.size.w) and v[3] == toI32(f.size.h);
            }
            log.print("[macos] state ok={s} saved={s}", .{ boolStr(state_ok), boolStr(saved_ok) });

            const drag_ok = std.mem.indexOf(u8, ipc.runtime_js, "startDragging") != null;
            log.print("[macos] drag ok={s} wiring-only", .{boolStr(drag_ok)});

            // 剪贴板：写→读→比对（事后还原）
            const prev = self.clipboardRead(self.alloc);
            const wrote = self.clipboardWrite("zilt-clip-probe");
            var clip_ok = wrote;
            if (self.clipboardRead(self.alloc)) |b| {
                clip_ok = clip_ok and std.mem.eql(u8, b, "zilt-clip-probe");
                self.alloc.free(b);
            } else clip_ok = false;
            if (prev) |pv| {
                _ = self.clipboardWrite(pv);
                self.alloc.free(pv);
            } else _ = self.clipboardWrite("");
            log.print("[macos] clipboard ok={s}", .{boolStr(clip_ok)});

            // 对话框：只验接线（runModal 会阻塞，CI 不调）
            const ctx0 = self.context(self.alloc, 0);
            const dialog_ok = ctx0.dialog_fn != null;
            log.print("[macos] dialog ok={s} wiring-only", .{boolStr(dialog_ok)});

            // 主菜单：条数 + 首项子菜单里是否有 Quit
            const app0 = msg0(Id, objc.cls("NSApplication"), "sharedApplication");
            var menu_ok = false;
            var menu_items: c_ulong = 0;
            if (msg0(?Id, app0, "mainMenu")) |mm| {
                menu_items = msg0(c_ulong, mm, "numberOfItems");
                if (menu_items >= 1) {
                    const item0 = objc.msgSend(*const fn (Id, Sel, c_ulong) callconv(.c) Id)(mm, objc.sel("itemAtIndex:"), 0);
                    if (msg0(?Id, item0, "submenu")) |sm| {
                        const n = msg0(c_ulong, sm, "numberOfItems");
                        if (n >= 1) {
                            const qi = objc.msgSend(*const fn (Id, Sel, c_ulong) callconv(.c) Id)(sm, objc.sel("itemAtIndex:"), n - 1);
                            if (msg0(?Id, qi, "title")) |tz| {
                                if (msg0(?[*:0]const u8, tz, "UTF8String")) |csz| {
                                    menu_ok = std.mem.eql(u8, std.mem.span(csz), "Quit");
                                }
                            }
                        }
                    }
                }
            }
            log.print("[macos] menu ok={s} items={d}", .{ boolStr(menu_ok), menu_items });

            var tray_action_ok = false;
            if (self.status_item) |si| {
                if (self.trayAttachEnabled()) {
                    // v1.0.1-e：attach 模式不挂 statusItem.menu → 查 button action + 自持菜单
                    const btn = msg0(?Id, si, "button");
                    if (btn) |b| tray_action_ok = msg0(?*anyopaque, b, "action") != null;
                } else if (msg0(?Id, si, "menu")) |tm| {
                    const cnt: c_ulong = msg0(c_ulong, tm, "numberOfItems");
                    if (cnt >= 1) {
                        const it0 = objc.msgSend(*const fn (Id, Sel, c_ulong) callconv(.c) Id)(tm, objc.sel("itemAtIndex:"), 0);
                        tray_action_ok = msg0(?*anyopaque, it0, "action") != null;
                    }
                }
            }
            log.print("[macos] tray action ok={s}", .{boolStr(tray_action_ok)});

            const tray_ok = self.status_item != null;
            log.print("[macos] tray ok={s}", .{boolStr(tray_ok)});

            const bundle0 = msg0(Id, objc.cls("NSBundle"), "mainBundle");
            const notify_ok = msg0(?Id, bundle0, "bundleIdentifier") == null;
            log.print("[macos] notify ok={s} guarded=no-bundle", .{boolStr(notify_ok)});

            var urlbuf: [96]u8 = undefined;
            const sch2 = if (config.deep_link) |d| d.scheme else "zilt";
            const sample = std.fmt.bufPrint(&urlbuf, "{s}://probe/x", .{sch2}) catch "";
            const deeplink_ok = self.matchUrl(sample) and !self.matchUrl("https://example.com");
            log.print("[macos] deeplink ok={s}", .{boolStr(deeplink_ok)});

            // 换一个 fd 再 flock 必须失败——只看 lock_fd >= 0 发现不了「锁被释放 / 锁的不是这个文件」
            const single_ok = !config.single_instance or self.singleLockHeld();
            log.print("[macos] single ok={s}", .{boolStr(single_ok)});

            var hk_out: ?*anyopaque = null;
            const hk_st = RegisterEventHotKey(122, 0x1000 | 0x0800, .{ .signature = 0x5a4c5448, .id = 99 }, GetApplicationEventTarget(), 0, &hk_out);
            const hotkey_ok = hk_st == 0;
            log.print("[macos] hotkey ok={s} status={d}", .{ boolStr(hotkey_ok), hk_st });

            if (self.pending_url) |u| {
                var dl: [512]u8 = undefined;
                if (std.fmt.bufPrint(&dl, "{{\"url\":\"{s}\"}}", .{u})) |j| {
                    self.emitWindowEvent(0, "deeplink", j);
                } else |_| {}
            }

            // ---- v0.4.8 WebView 深度 ----
            var wv_zoom_ok = false;
            if (self.webviewRequest(0, self.alloc, .{ .zoom = 1.25 })) |r| {
                self.alloc.free(r);
                if (self.webviewRequest(0, self.alloc, .{ .get_zoom = {} })) |js| {
                    wv_zoom_ok = std.mem.indexOf(u8, js, "1.25") != null;
                    self.alloc.free(js);
                } else |_| {}
            } else |_| {}
            if (self.webviewRequest(0, self.alloc, .{ .zoom = 1.0 })) |r| self.alloc.free(r) else |_| {}
            log.print("[macos] webview zoom ok={s}", .{boolStr(wv_zoom_ok)});

            var dv_ok = false;
            if (self.webviewRequest(0, self.alloc, .{ .devtools = .open })) |r| {
                self.alloc.free(r);
                dv_ok = self.inspectable;
                if (self.webviewRequest(0, self.alloc, .{ .devtools = .close })) |r2| self.alloc.free(r2) else |_| {}
            } else |_| {}
            log.print("[macos] webview devtools ok={s}", .{boolStr(dv_ok)});

            var print_ok = false;
            if (self.webviewRequest(0, self.alloc, .{ .print = .browser })) |r| {
                self.alloc.free(r);
                print_ok = true;
            } else |_| {}
            log.print("[macos] webview print ok={s} wiring-only", .{boolStr(print_ok)});

            var pdf_ok = false;
            var pbuf: [512]u8 = undefined;
            if (std.c.getenv("TMPDIR")) |tmp0| {
                if (std.fmt.bufPrint(&pbuf, "{s}zilt-probe.pdf", .{std.mem.span(tmp0)})) |pth| {
                    if (self.webviewRequest(0, self.alloc, .{ .print_to_pdf = .{ .path = pth, .rid = 7 } })) |r| {
                        self.alloc.free(r);
                        const fm = msg0(Id, objc.cls("NSFileManager"), "defaultManager");
                        const ns_p = objc.nsString(pth.ptr, pth.len);
                        const exists = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) bool)(fm, objc.sel("fileExistsAtPath:"), ns_p);
                        if (exists) {
                            if (objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) ?Id)(objc.cls("NSData"), objc.sel("dataWithContentsOfFile:"), ns_p)) |data| {
                                const n: c_ulong = msg0(c_ulong, data, "length");
                                pdf_ok = n > 1000;
                            }
                        }
                    } else |_| {}
                } else |_| {}
            }
            log.print("[macos] webview pdf ok={s}", .{boolStr(pdf_ok)});

            const dl_dlg = msg0(Id, objc.cls("ZiltDownloadDelegate"), "new");
            const dl_sel = objc.sel("download:decideDestinationUsingResponse:suggestedFilename:completionHandler:");
            const dl_ok = objc.msgSend(*const fn (Id, Sel, Sel) callconv(.c) bool)(dl_dlg, objc.sel("respondsToSelector:"), dl_sel);
            log.print("[macos] webview download ok={s} wiring-only", .{boolStr(dl_ok)});

            const ui_dlg = msg0(Id, objc.cls("ZiltUIDelegate"), "new");
            const perm_sel = objc.sel("webView:requestMediaCapturePermissionForOrigin:initiatedByFrame:type:decisionHandler:");
            const perm_ok = objc.msgSend(*const fn (Id, Sel, Sel) callconv(.c) bool)(ui_dlg, objc.sel("respondsToSelector:"), perm_sel);
            log.print("[macos] webview permission ok={s} wiring-only", .{boolStr(perm_ok)});

            var drop_ok = false;
            if (msg0(?Id, self.webview, "class")) |k| {
                if (msg0(?Id, k, "description")) |nmz| {
                    if (msg0(?[*:0]const u8, nmz, "UTF8String")) |csz| {
                        drop_ok = std.mem.eql(u8, std.mem.span(csz), "ZiltWebView");
                    }
                }
            }
            log.print("[macos] webview drop ok={s}", .{boolStr(drop_ok)});

            const events_ok = self.ev_moved > 0 and self.ev_resized > 0;
            log.print("[macos] window events ok={s} moved={d} resized={d} focus={d} blur={d}", .{
                boolStr(events_ok), self.ev_moved, self.ev_resized, self.ev_focus, self.ev_blur,
            });

            const good = ok and size_ok and json_ok and appearance_ok and win_cmds_ok and events_ok and theme_ok and dock_ok and vibrancy_ok and state_ok and drag_ok and clip_ok and dialog_ok and menu_ok and tray_ok and tray_action_ok and notify_ok and deeplink_ok and single_ok and hotkey_ok and wv_zoom_ok and dv_ok and print_ok and pdf_ok and dl_ok and perm_ok and drop_ok and self.runSpawnProbe() and self.runProfileProbe();
            log.print("[macos] window ops ok={s} content={d}x{d} json={s}", .{
                boolStr(good),
                dimToU32(cs.w),
                dimToU32(cs.h),
                boolStr(json_ok),
            });
            return good;
        }

        // ------------------------------------------------------------------
        // v0.4.5 多窗口：id 0 = 主窗口；id 1.. = wins 里的附加窗口
        // ------------------------------------------------------------------
        fn targetWindow(self: *Self, window_id: u32) ?Id {
            if (window_id == 0) return self.window;
            for (self.wins.items) |it| {
                if (it.id == window_id) return it.win;
            }
            return null;
        }

        fn webviewFor(self: *Self, window_id: u32) Id {
            if (window_id == 0) return self.webview;
            for (self.wins.items) |it| {
                if (it.id == window_id) return it.webview;
            }
            return self.webview;
        }

        fn windowIdOf(self: *Self, wv: ?Id) u32 {
            const w = wv orelse return 0;
            if (w == self.webview) return 0;
            for (self.wins.items) |it| {
                if (it.webview == w) return it.id;
            }
            return 0;
        }

        fn windowIdOfWindow(self: *Self, win: Id) u32 {
            if (win == self.window) return 0;
            for (self.wins.items) |it| {
                if (it.win == win) return it.id;
            }
            return 0;
        }

        /// v1.0.1-e：区分主 webview 与子 webview（消息路由用；子 webview 归属其所在窗口）。
        fn windowIdForWebview(self: *Self, wv: ?Id) u32 {
            const w = wv orelse return 0;
            for (self.children.items) |c| {
                if (c.webview == w) return c.window_id;
            }
            return self.windowIdOf(wv);
        }

        fn emitWindowEvent(self: *Self, window_id: u32, name: []const u8, payload: []const u8) void {
            // v0.7.6：宿主事件 → 订阅插件（window_id=0 覆盖主窗口/全局事件，避免
            // emitAllEvent 的每窗重复转发）
            if (window_id == 0) {
                if (self.plugins) |h| h.onHostEvent(name, payload);
            }
            const msg = ipc.encodeEvent(self.alloc, name, payload) catch return;
            defer self.alloc.free(msg);
            self.deliverAsync(window_id, msg);
        }

        /// 同 deliver，但一律异步转主线程：delegate 回调内直接 evaluate 会被丢弃
        fn deliverAsync(self: *Self, window_id: u32, json: []const u8) void {
            lockSpin(&self.out_mutex);
            const copy = self.alloc.dupe(u8, json) catch {
                self.out_mutex.unlock();
                return;
            };
            self.out_queue.append(self.alloc, .{ .window_id = window_id, .json = copy }) catch {
                self.out_mutex.unlock();
                self.alloc.free(copy);
                return;
            };
            self.out_mutex.unlock();
            _ = objc.msgSend(*const fn (Id, Sel, Sel, ?Id, bool) callconv(.c) void)(
                mainQueueObject(),
                objc.sel("performSelectorOnMainThread:withObject:waitUntilDone:"),
                objc.sel("drain:"),
                @as(?Id, null),
                false,
            );
        }

        fn isDarkAppearance(self: *Self) bool {
            _ = self;
            const app = msg0(Id, objc.cls("NSApplication"), "sharedApplication");
            const eff = msg0(?Id, app, "effectiveAppearance") orelse return false;
            const nm = msg0(?Id, eff, "name") orelse return false;
            const c = msg0(?[*:0]const u8, nm, "UTF8String") orelse return false;
            return std.mem.indexOf(u8, std.mem.span(c), "Dark") != null;
        }

        /// 主题变化统一出口：冒烟轮询与分布式通知都走这里（首个基线不发光）。
        fn onThemeMaybeChanged(self: *Self) void {
            const cur = self.isDarkAppearance();
            if (self.last_dark) |prev| {
                if (prev != cur) self.emitAllEvent("themeChanged", if (cur)
                    "{\"appearance\":\"dark\"}"
                else
                    "{\"appearance\":\"light\"}");
            }
            self.last_dark = cur;
        }

        /// 系统级事件（电源/会话/主题）广播到所有窗口（对齐 Linux：载荷 null）
        fn emitAllEvent(self: *Self, name: []const u8, payload: []const u8) void {
            self.emitWindowEvent(0, name, payload);
            for (self.wins.items) |w| self.emitWindowEvent(w.id, name, payload);
        }

        fn setDarkAppearance(self: *Self, dark: bool) void {
            _ = self;
            const app = msg0(Id, objc.cls("NSApplication"), "sharedApplication");
            const nm: [:0]const u8 = if (dark) "NSAppearanceNameDarkAqua" else "NSAppearanceNameAqua";
            const ap = msg1(Id, objc.cls("NSAppearance"), "appearanceNamed:", objc.nsStringZ(nm));
            _ = msg1(void, app, "setAppearance:", ap);
        }

        fn pumpFor(self: *Self, seconds: f64) void {
            _ = self;
            const rl = msg0(Id, objc.cls("NSRunLoop"), "currentRunLoop");
            const d = objc.msgSend(*const fn (Id, Sel, f64) callconv(.c) Id)(
                objc.cls("NSDate"),
                objc.sel("dateWithTimeIntervalSinceNow:"),
                seconds,
            );
            _ = msg1(void, rl, "runUntilDate:", d);
        }

        fn newNSWindow(_: *Self, title: []const u8, w: u32, h: u32, resizable: bool) !Id {
            const raw = msg0(Id, objc.cls("ZiltWindow"), "alloc");
            var mask: c_ulong = 1 | 2 | 4;
            if (resizable) mask |= 8;
            const win = objc.msgSend(*const fn (Id, Sel, Rect, c_ulong, c_ulong, bool) callconv(.c) Id)(
                raw,
                objc.sel("initWithContentRect:styleMask:backing:defer:"),
                .{
                    .x = 240,
                    .y = 240,
                    .w = @floatFromInt(w),
                    .h = @floatFromInt(h),
                },
                mask,
                2,
                false,
            );
            if (@intFromPtr(win) == 0) return error.WindowCreationFailed;
            _ = msg1(void, win, "setTitle:", objc.nsString(title.ptr, title.len));
            _ = msg1(void, win, "setReleasedWhenClosed:", false);
            _ = msg1(void, win, "setDelegate:", msg0(Id, objc.cls("ZiltWindowDelegate"), "new"));
            _ = msg1(void, win, "makeKeyAndOrderFront:", @as(?Id, null));
            return win;
        }

        fn spawnWindowEntry(backend: *anyopaque, opts: ipc.WindowOptions) anyerror!?u32 {
            const self: *Self = @ptrCast(@alignCast(backend));
            if (!isMainThread()) {
                log.print("[macos] spawn_window off-main-thread → refused", .{});
                return null;
            }
            const win = self.newNSWindow(opts.title, opts.width, opts.height, opts.resizable) catch return null;
            const wv = self.makeWebView(opts.width, opts.height, .{
                .incognito = opts.incognito,
                .partition = opts.partition,
                .proxy = opts.proxy,
            }) catch return null;
            _ = msg1(void, wv, "setAccessibilityLabel:", objc.nsString(opts.title.ptr, opts.title.len));
            _ = msg1(void, win, "setContentView:", wv);
            self.loadUrlIn(wv, opts.url) catch {};
            const id = self.next_win_id;
            self.next_win_id += 1;
            const kb_copy: []const Config.Hotkey = if (opts.key_bindings) |kb|
                (self.alloc.dupe(Config.Hotkey, kb) catch &.{})
            else
                &.{};
            const label: []const u8 = if (opts.label) |l|
                (self.alloc.dupe(u8, l) catch &.{})
            else
                (std.fmt.allocPrint(self.alloc, "window-{d}", .{id}) catch &.{});
            // v1.0.1-e：窗口形状 mask（CALayer alpha mask；渲染裁剪，命中区仍为矩形）
            const mask_layer = if (opts.mask) |mp| self.applyWindowMask(win, wv, mp) else null;
            self.wins.append(self.alloc, .{
                .id = id,
                .win = win,
                .webview = wv,
                .hide_on_focus_lost = opts.hide_on_focus_lost,
                .prevent_overflow = opts.prevent_overflow,
                .key_bindings = kb_copy,
                .label = label,
                .mask_layer = mask_layer,
            }) catch return null;
            if (!opts.visible) _ = msg1(void, win, "orderOut:", @as(?Id, null));
            log.print("[macos] window created id={d} {d}x{d} label={s}", .{ id, opts.width, opts.height, label });
            return id;
        }


        // 冒烟：有界 runloop + 页面/IPC 探针
        // ------------------------------------------------------------------
        fn smokeLoop(self: *Self) !void {
            const NSDate = objc.cls("NSDate");
            const mode = objc.nsStringZ("kCFRunLoopDefaultMode");
            const deadline = objc.msgSend(*const fn (Class, Sel, f64) callconv(.c) Id)(
                NSDate,
                objc.sel("dateWithTimeIntervalSinceNow:"),
                @as(f64, @floatFromInt(self.smoke_ms)) / 1000.0,
            );
            log.print("[macos] event loop start", .{});
            // HTTP 探针是异步的：deadline 到了但结果还没回来时，最多再泵 8s 事件
            // （deliverAsync 靠主线程 drain，不泵就收不到 httpResponse）
            var http_grace: f64 = 8.0;
            while (true) {
                // v0.4.5 基建：每轮泵手动 autorelease pool——dateWithTimeIntervalSinceNow:
                // 等返回 autoreleased 对象，不回收就是每 50ms 泄一个（长跑必泄）
                const pool = objc.objc_autoreleasePoolPush();
                defer objc.objc_autoreleasePoolPop(pool);
                const until = objc.msgSend(*const fn (Class, Sel, f64) callconv(.c) Id)(
                    NSDate,
                    objc.sel("dateWithTimeIntervalSinceNow:"),
                    0.05,
                );
                if (objc.msgSend(*const fn (Id, Sel, c_ulong, Id, Id, bool) callconv(.c) ?Id)(
                    self.app,
                    objc.sel("nextEventMatchingMask:untilDate:inMode:dequeue:"),
                    ~@as(c_ulong, 0),
                    until,
                    mode,
                    true,
                )) |ev| {
                    _ = msg1(void, self.app, "sendEvent:", ev);
                }
                self.onThemeMaybeChanged();
                if (self.sys_probe_posted and !self.theme_logged and self.theme_notes > 0) {
                    self.theme_logged = true;
                    log.print("[macos] theme observer ok=true", .{});
                }
                if (self.page_loaded and !self.probe_sent) {
                    self.probe_sent = true;
                    self.evalScript(self.webview, probe_js);
                    self.win_ops_ok = self.runWindowOpsProbe();
                    self.store_ok = self.runStoreProbe();
                    self.updater_ok = self.runUpdaterProbe();
                    self.plugin_ok = self.runPluginProbe();
                    log.print("[macos] plugin ok={s}", .{boolStr(self.plugin_ok)});
                    self.win_ops_ok = self.win_ops_ok and self.runSystemProbe();
                    // v0.10.5：HTTP 冒烟（仅 ZILT_HTTP_PROBE_URL 设置时）
                    self.startHttpProbe();
                    log.print("[macos] probe sent", .{});
                }
                const left = msg0(f64, deadline, "timeIntervalSinceNow");
                if (left <= 0) {
                    if (self.http_probe_id != 0 and
                        !self.http_probe_done.load(.seq_cst) and
                        http_grace > 0)
                    {
                        http_grace -= 0.05;
                    } else break;
                }
            }
            if (self.sys_probe_posted and !self.theme_logged) log.print("[macos] theme observer ok=false", .{});
            // HTTP 探针超时（宽限窗口用尽仍未收到 httpResponse）
            if (self.http_probe_id != 0 and !self.http_probe_done.load(.seq_cst)) {
                log.print("[macos] http ok=false err=timeout", .{});
            }
            var lock_path_buf: [1024]u8 = undefined;
            log.print("[macos] single lock held at exit={s} fd={d} path={s}", .{
                boolStr(self.singleLockHeld()),
                self.lock_fd,
                self.lockFdPath(&lock_path_buf) orelse "?",
            });
            log.print("[macos] smoke done, exiting (loaded={s} ipc={s} greet={s})", .{
                boolStr(self.page_loaded), boolStr(self.ipc_seen), boolStr(self.ipc_ok),
            });
            if (!self.page_loaded) return error.PageNotLoaded;
            if (!self.ipc_seen) return error.IpcProbeMissing;
            if (!self.ipc_ok) return error.IpcRoundtripFailed;
            if (!self.win_ops_ok) return error.WindowOpsFailed;
            if (!self.plugin_ok) return error.PluginProbeFailed;
        }

        // ------------------------------------------------------------------
        // 运行时类 + 回调
        // ------------------------------------------------------------------
        fn registerClasses() void {
            // v1.0.1-d：NSWindow 子类——窗口级按键绑定（window.create({keyBindings})）
            _ = objc.defineSubclass("ZiltWindow", "NSWindow", &.{}, &.{
                .{ .name = "performKeyEquivalent:", .imp = imp(&onWindowKeyEquivalent), .types = "c@:@" },
                .{ .name = "keyDown:", .imp = imp(&onWindowKeyDown), .types = "v@:@" },
            });
            _ = objc.defineClass("ZiltWindowDelegate", null, &.{
                .{ .name = "windowWillClose:", .imp = imp(&onWindowClose), .types = "v@:@" },
                .{ .name = "windowDidMove:", .imp = imp(&onWindowDidMove), .types = "v@:@" },
                .{ .name = "windowDidResize:", .imp = imp(&onWindowDidResize), .types = "v@:@" },
                .{ .name = "windowDidBecomeKey:", .imp = imp(&onWindowDidBecomeKey), .types = "v@:@" },
                .{ .name = "windowDidResignKey:", .imp = imp(&onWindowDidResignKey), .types = "v@:@" },
                .{ .name = "trayMenuAction:", .imp = imp(&onTrayMenuAction), .types = "v@:@" },
                .{ .name = "trayAttachAction:", .imp = imp(&onTrayAttachAction), .types = "v@:@" },
                .{ .name = "appMenuAction:", .imp = imp(&onAppMenuAction), .types = "v@:@" },
            });
            _ = objc.defineClass("ZiltNavigationDelegate", "WKNavigationDelegate", &.{
                .{ .name = "webView:didFinishNavigation:", .imp = imp(&onNavigateFinish), .types = "v@:@@" },
                .{ .name = "webView:navigationResponse:didBecomeDownload:", .imp = imp(&onNavBecameDownload), .types = "v@:@@" },
            });
            _ = objc.defineClass("ZiltSchemeHandler", "WKURLSchemeHandler", &.{
                .{ .name = "webView:startURLSchemeTask:", .imp = imp(&onStartTask), .types = "v@:@@" },
                .{ .name = "webView:stopURLSchemeTask:", .imp = imp(&onStopTask), .types = "v@:@@" },
            });
            _ = objc.defineClass("ZiltMessageHandler", "WKScriptMessageHandler", &.{
                .{ .name = "userContentController:didReceiveScriptMessage:", .imp = imp(&onScriptMessage), .types = "v@:@@" },
            });
            _ = objc.defineClass("ZiltSystemObserver", null, &.{
                .{ .name = "onWorkspaceNote:", .imp = imp(&onWorkspaceNote), .types = "v@:@" },
                .{ .name = "onThemeNote:", .imp = imp(&onThemeNote), .types = "v@:@" },
            });
            _ = objc.defineClass("ZiltMainQueue", null, &.{
                .{ .name = "drain:", .imp = imp(&onDrain), .types = "v@:@" },
                .{ .name = "rebuildMenus:", .imp = imp(&onMainRebuildMenus), .types = "v@:@" },
            });
            _ = objc.defineClass("ZiltAppDelegate", null, &.{
                .{ .name = "application:openFiles:", .imp = imp(&onOpenFiles), .types = "v@:@@" },
            });
            _ = objc.defineClass("ZiltDownloadDelegate", null, &.{
                .{ .name = "download:decideDestinationUsingResponse:suggestedFilename:completionHandler:", .imp = imp(&onDecideDestination), .types = "v@:@@@@" },
                .{ .name = "downloadDidFinish:", .imp = imp(&onDownloadFinished), .types = "v@:@" },
                .{ .name = "download:didFailWithError:", .imp = imp(&onDownloadFailed), .types = "v@:@@" },
            });
            _ = objc.defineClass("ZiltUIDelegate", null, &.{
                .{ .name = "webView:requestMediaCapturePermissionForOrigin:initiatedByFrame:type:decisionHandler:", .imp = imp(&onMediaCapturePermission), .types = "v@:@@@l@" },
                // v1.0.1-f：window.open / target=_blank 策略（四态 deny/external/new_window/hook）
                .{ .name = "webView:createWebViewWithConfiguration:forNavigationAction:windowFeatures:", .imp = imp(&onCreateWebView), .types = "@@:@@@@" },
            });
            _ = objc.defineSubclass("ZiltWebView", "WKWebView", &.{}, &.{
                .{ .name = "draggingEntered:", .imp = imp(&onDragEntered), .types = "Q@:@" },
                .{ .name = "performDragOperation:", .imp = imp(&onPerformDrag), .types = "c@:@" },
                .{ .name = "draggingExited:", .imp = imp(&onDragExited), .types = "v@:@" },
            });
        }

        fn onWindowDidMove(_: Id, _: Sel, note: Id) callconv(.c) void {
            // 窗口 delegate 的 did*: 传的是 NSNotification，不是 NSWindow
            const window = msg0(?Id, note, "object") orelse return;
            inst.ev_moved += 1;
            // v1.0.1-d：prevent_overflow——夹回显示器工作区（setFrame 触发的下一次通知带最终位置）
            if (inst.enforcePreventOverflow(window)) return;
            // v0.10.7：moveDebounce（前缘节流；0 = 关闭）
            if (inst.move_debounce_ms > 0) {
                const now = std.Io.Timestamp.now(fs_shared.sharedIo(), .real).toMilliseconds();
                if (now - inst.last_move_ms < @as(i64, inst.move_debounce_ms)) return;
                inst.last_move_ms = now;
            }
            const f = frameOf(window);
            const id = inst.windowIdOfWindow(window);
            const payload = std.fmt.allocPrint(inst.alloc, "{{\"id\":{d},\"x\":{d},\"y\":{d}}}", .{
                id,
                toI32(f.origin.x),
                toI32(screenHeight() - (f.origin.y + f.size.h)),
            }) catch return;
            defer inst.alloc.free(payload);
            inst.emitWindowEvent(id, "windowMoved", payload);
        }

        fn onWindowDidResize(_: Id, _: Sel, note: Id) callconv(.c) void {
            // 窗口 delegate 的 did*: 传的是 NSNotification，不是 NSWindow
            const window = msg0(?Id, note, "object") orelse return;
            inst.ev_resized += 1;
            // v1.0.1-e：尺寸变化时同步窗口形状 mask 的 layer frame
            inst.syncMaskFrame(window);
            // v1.0.1-d：prevent_overflow——尺寸/位置超工作区时夹回
            if (inst.enforcePreventOverflow(window)) return;
            const f = frameOf(window);
            const id = inst.windowIdOfWindow(window);
            const payload = std.fmt.allocPrint(inst.alloc, "{{\"id\":{d},\"width\":{d},\"height\":{d}}}", .{
                id,
                toI32(f.size.w),
                toI32(f.size.h),
            }) catch return;
            defer inst.alloc.free(payload);
            inst.emitWindowEvent(id, "windowResized", payload);
        }

        fn onWindowDidBecomeKey(_: Id, _: Sel, note: Id) callconv(.c) void {
            // 窗口 delegate 的 did*: 传的是 NSNotification，不是 NSWindow
            const window = msg0(?Id, note, "object") orelse return;
            inst.ev_focus += 1;
            const id = inst.windowIdOfWindow(window);
            const payload = std.fmt.allocPrint(inst.alloc, "{{\"id\":{d}}}", .{id}) catch return;
            defer inst.alloc.free(payload);
            inst.emitWindowEvent(id, "windowFocus", payload);
        }

        fn onWindowDidResignKey(_: Id, _: Sel, note: Id) callconv(.c) void {
            // 窗口 delegate 的 did*: 传的是 NSNotification，不是 NSWindow
            const window = msg0(?Id, note, "object") orelse return;
            inst.ev_blur += 1;
            const id = inst.windowIdOfWindow(window);
            const payload = std.fmt.allocPrint(inst.alloc, "{{\"id\":{d}}}", .{id}) catch return;
            defer inst.alloc.free(payload);
            inst.emitWindowEvent(id, "windowBlur", payload);
            // v1.0.1-d：hide_on_focus_lost（托盘弹窗类窗口失焦即隐藏）
            if (inst.stateForWindow(window)) |st| {
                if (st.hide_on_focus_lost) _ = msg1(void, window, "orderOut:", @as(?Id, null));
            }
        }

        fn onWindowClose(_: Id, _: Sel, window: Id) callconv(.c) void {
            _ = inst.saveWindowState();
            inst.failEvalsFor(inst.windowIdOfWindow(window));
            const is_primary = window == inst.window;
            var idx: ?usize = null;
            for (inst.wins.items, 0..) |it, i| {
                if (it.win == window) idx = i;
            }
            if (idx) |i| _ = inst.wins.orderedRemove(i);
            const left = inst.wins.items.len + @as(usize, if (is_primary) 0 else 1);
            if (left == 0) {
                log.print("[macos] last window closing → terminate", .{});
                msg1(void, inst.app, "terminate:", @as(?Id, null));
            } else {
                log.print("[macos] window closed, {d} left", .{left});
            }
        }

        fn onNavigateFinish(_: Id, _: Sel, view: Id, _: Id) callconv(.c) void {
            if (view == inst.webview) {
                inst.page_loaded = true;
            } else {
                log.print("[macos] secondary window loaded id={d}", .{inst.windowIdOf(view)});
            }
            log.print("[macos] page loaded", .{});
        }

        fn onStartTask(_: Id, _: Sel, _: Id, task: Id) callconv(.c) void {
            inst.serveTask(task);
        }

        fn onStopTask(_: Id, _: Sel, _: Id, _: Id) callconv(.c) void {}

        fn onWorkspaceNote(_: Id, _: Sel, note: Id) callconv(.c) void {
            inst.workspace_notes += 1;
            const nm = msg0(?Id, note, "name") orelse return;
            const c = msg0(?[*:0]const u8, nm, "UTF8String") orelse return;
            const name = power.macWorkspaceEventName(std.mem.span(c)) orelse return;
            log.print("[macos] system event: {s}", .{name});
            inst.emitAllEvent(name, "null");
        }

        fn onThemeNote(_: Id, _: Sel, _: Id) callconv(.c) void {
            inst.theme_notes += 1;
            inst.onThemeMaybeChanged();
        }

        fn onDrain(_: Id, _: Sel, _: Id) callconv(.c) void {
            inst.drain();
        }

        fn onScriptMessage(_: Id, _: Sel, _: Id, message: Id) callconv(.c) void {
            const body = msg0(Id, message, "body");
            const json = objc.jsonFromId(inst.alloc, body) orelse return;
            defer inst.alloc.free(json);
            inst.handleRaw(inst.windowIdForWebview(msg0(?Id, message, "webView")), json);
        }

        // ------------------------------------------------------------------
        // 小工具
        // ------------------------------------------------------------------
        /// 主菜单：应用菜单（含 Quit）+ config.menu + Host .app 条目。
        fn buildMenu(self: *Self) void {
            self.rebuildAppMenu();
        }

        fn selectorName(kind: MenuSelector) [*:0]const u8 {
            return switch (kind) {
                .app_menu => "appMenuAction:",
                .tray_menu => "trayMenuAction:",
            };
        }

        fn rebuildAppMenu(self: *Self) void {
            const app = msg0(Id, objc.cls("NSApplication"), "sharedApplication");
            const main_menu = objc.allocInit(objc.cls("NSMenu"));
            _ = msg1(void, main_menu, "setTitle:", objc.nsStringZ("MainMenu"));

            const app_item = objc.allocInit(objc.cls("NSMenuItem"));
            _ = msg1(void, main_menu, "addItem:", app_item);

            const sub = objc.allocInit(objc.cls("NSMenu"));
            _ = msg1(void, sub, "setTitle:", objc.nsString(config.title.ptr, config.title.len));

            const quit_item = objc.allocInit(objc.cls("NSMenuItem"));
            _ = msg1(void, quit_item, "setTitle:", objc.nsStringZ("Quit"));
            _ = objc.msgSend(*const fn (Id, Sel, ?Id) callconv(.c) void)(quit_item, objc.sel("setTarget:"), app);
            _ = objc.msgSend(*const fn (Id, Sel, Sel) callconv(.c) void)(quit_item, objc.sel("setAction:"), objc.sel("terminate:"));
            _ = msg1(void, sub, "addItem:", quit_item);

            _ = msg1(void, app_item, "setSubmenu:", sub);

            if (config.menu) |items| self.appendConfigMenu(main_menu, items, .app_menu);

            var entries: []plugin_host.MenuEntry = &.{};
            var entries_owned = false;
            if (self.pluginMenuEntries()) |owned| {
                entries = owned;
                entries_owned = true;
            } else |err| {
                log.print("[plugin-menu] app registry read failed: {s}", .{@errorName(err)});
            }
            defer if (entries_owned) self.freePluginMenuEntries(entries);
            self.appendPluginMenu(main_menu, entries, .app, .app_menu);

            _ = msg1(void, app, "setMainMenu:", main_menu);
            log.print("[macos] app menu built ({d} plugin entries)", .{entries.len});
        }

        /// config.menu / config.tray.menu：子菜单递归；"-" 分隔；叶子 id 存
        /// representedObject（AppKit 持有），点击统一走 selectorName(kind)。
        fn appendConfigMenu(self: *Self, menu: Id, items: []const Config.MenuItem, kind: MenuSelector) void {
            for (items) |item| {
                if (std.mem.eql(u8, item.label, "-")) {
                    _ = msg1(void, menu, "addItem:", msg0(Id, objc.cls("NSMenuItem"), "separatorItem"));
                    continue;
                }
                if (item.items) |sub_items| {
                    const parent = objc.allocInit(objc.cls("NSMenuItem"));
                    _ = msg1(void, parent, "setTitle:", objc.nsString(item.label.ptr, item.label.len));
                    const submenu = objc.allocInit(objc.cls("NSMenu"));
                    _ = msg1(void, submenu, "setTitle:", objc.nsString(item.label.ptr, item.label.len));
                    self.appendConfigMenu(submenu, sub_items, kind);
                    _ = msg1(void, parent, "setSubmenu:", submenu);
                    _ = msg1(void, menu, "addItem:", parent);
                    continue;
                }
                // 托盘历史行为：缺 id 回退 label；app 菜单无 id 的叶子置灰。
                var id: []const u8 = undefined;
                if (item.id) |value| {
                    id = value;
                } else if (kind == .tray_menu) {
                    id = item.label;
                } else {
                    const disabled = objc.allocInit(objc.cls("NSMenuItem"));
                    _ = msg1(void, disabled, "setTitle:", objc.nsString(item.label.ptr, item.label.len));
                    _ = msg1(void, disabled, "setEnabled:", false);
                    _ = msg1(void, menu, "addItem:", disabled);
                    continue;
                }
                const mi = self.makeMenuItem(item.label, id, item.accel, selectorName(kind)) orelse continue;
                _ = msg1(void, menu, "addItem:", mi);
            }
        }

        fn appendPluginMenu(
            self: *Self,
            menu: Id,
            entries: []const plugin_host.MenuEntry,
            location: plugin_manifest.MenuLocation,
            kind: MenuSelector,
        ) void {
            for (entries) |entry| {
                if (entry.location != location) continue;
                const mi = self.makeMenuItem(entry.label, entry.id, entry.accel, selectorName(kind)) orelse continue;
                _ = msg1(void, menu, "addItem:", mi);
            }
        }

        fn makeMenuItem(self: *Self, title: []const u8, id: []const u8, accel: ?[]const u8, selector: [*:0]const u8) ?Id {
            const mi = objc.allocInit(objc.cls("NSMenuItem"));
            _ = msg1(void, mi, "setTitle:", objc.nsString(title.ptr, title.len));
            _ = objc.msgSend(*const fn (Id, Sel, ?Id) callconv(.c) void)(mi, objc.sel("setTarget:"), self.menuTarget());
            _ = objc.msgSend(*const fn (Id, Sel, Sel) callconv(.c) void)(mi, objc.sel("setAction:"), objc.sel(selector));
            // 字符串 id 由 NSMenuItem 持有，不依赖临时 Zig 指针。
            _ = msg1(void, mi, "setRepresentedObject:", objc.nsString(id.ptr, id.len));
            if (accel) |value| applyKeyEquivalent(mi, value);
            return mi;
        }

        /// 目标对象跨重建复用：NSMenuItem.target 是弱引用，必须由 backend 存活持有。
        fn menuTarget(self: *Self) Id {
            if (self.menu_delegate) |delegate| return delegate;
            const delegate = objc.allocInit(objc.cls("ZiltWindowDelegate"));
            self.menu_delegate = delegate;
            return delegate;
        }

        /// 加速键 → NSMenuItem keyEquivalent（右侧原生展示；解析失败静默跳过）。
        fn applyKeyEquivalent(item: Id, accel: []const u8) void {
            var mods: c_ulong = 0;
            var key: ?[]const u8 = null;
            var it = std.mem.splitScalar(u8, accel, '+');
            while (it.next()) |raw| {
                const part = std.mem.trim(u8, raw, " \t");
                if (part.len == 0) continue;
                if (std.ascii.eqlIgnoreCase(part, "ctrl") or std.ascii.eqlIgnoreCase(part, "control")) {
                    mods |= 1 << 18; // NSEventModifierFlagControl
                } else if (std.ascii.eqlIgnoreCase(part, "shift")) {
                    mods |= 1 << 17; // NSEventModifierFlagShift
                } else if (std.ascii.eqlIgnoreCase(part, "alt") or std.ascii.eqlIgnoreCase(part, "option")) {
                    mods |= 1 << 19; // NSEventModifierFlagOption
                } else if (std.ascii.eqlIgnoreCase(part, "cmd") or std.ascii.eqlIgnoreCase(part, "command") or
                    std.ascii.eqlIgnoreCase(part, "super") or std.ascii.eqlIgnoreCase(part, "meta"))
                {
                    mods |= 1 << 20; // NSEventModifierFlagCommand
                } else {
                    key = part;
                }
            }
            const k = key orelse return;
            var buf: [4]u8 = undefined;
            var key_slice: []const u8 = undefined;
            if (k.len == 1) {
                buf[0] = std.ascii.toLower(k[0]);
                key_slice = buf[0..1];
            } else if (k.len >= 2 and (k[0] == 'f' or k[0] == 'F')) {
                const n = std.fmt.parseInt(u8, k[1..], 10) catch return;
                if (n < 1 or n > 24) return;
                // F1–F24 = U+F704–U+F71B；先落到 u16 再窄化，避免 u8 溢出。
                const code: u21 = @intCast(0xF704 + @as(u16, n - 1));
                const len = std.unicode.utf8Encode(code, &buf) catch return;
                key_slice = buf[0..len];
            } else return;
            _ = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) void)(
                item,
                objc.sel("setKeyEquivalent:"),
                objc.nsString(key_slice.ptr, key_slice.len),
            );
            _ = objc.msgSend(*const fn (Id, Sel, c_ulong) callconv(.c) void)(
                item,
                objc.sel("setKeyEquivalentModifierMask:"),
                mods,
            );
        }

        fn pluginMenuEntries(self: *Self) ![]plugin_host.MenuEntry {
            const host = self.plugins orelse return &.{};
            return host.menuEntries(self.alloc);
        }

        fn freePluginMenuEntries(self: *Self, entries: []const plugin_host.MenuEntry) void {
            for (entries) |entry| {
                self.alloc.free(entry.plugin);
                self.alloc.free(entry.id);
                self.alloc.free(entry.label);
                self.alloc.free(entry.command);
                if (entry.accel) |accel| self.alloc.free(accel);
            }
            self.alloc.free(entries);
        }

        fn hasPluginTrayEntries(entries: []const plugin_host.MenuEntry) bool {
            for (entries) |entry| {
                if (entry.location == .tray) return true;
            }
            return false;
        }

        /// Host 菜单变化：主线程直接重建，其余线程经 ZiltMainQueue 封送。
        fn pluginMenuChanged(user: ?*anyopaque) void {
            const self: *Self = @ptrCast(@alignCast(user orelse return));
            self.plugin_menu_dirty.store(true, .release);
            if (isMainThread()) {
                self.rebuildPluginMenus();
                return;
            }
            _ = objc.msgSend(*const fn (Id, Sel, Sel, ?Id, bool) callconv(.c) void)(
                mainQueueObject(),
                objc.sel("performSelectorOnMainThread:withObject:waitUntilDone:"),
                objc.sel("rebuildMenus:"),
                @as(?Id, null),
                false,
            );
        }

        fn onMainRebuildMenus(_: Id, _: Sel, _: ?Id) callconv(.c) void {
            inst.rebuildPluginMenus();
        }

        fn rebuildPluginMenus(self: *Self) void {
            _ = self.plugin_menu_dirty.swap(false, .acq_rel);
            self.rebuildAppMenu();
            self.rebuildTrayMenu();
        }

        /// v0.8.2 冒烟：程序化触发 app/tray 插件菜单（无人工点击），并验证命令回环。
        fn runPluginMenuProbe(self: *Self) void {
            const host = self.plugins orelse return;
            const entries = self.pluginMenuEntries() catch return;
            defer self.freePluginMenuEntries(entries);

            var app_ok = false;
            var tray_ok = false;
            const app = msg0(Id, objc.cls("NSApplication"), "sharedApplication");
            for (entries) |entry| {
                if (entry.location == .app and !app_ok) {
                    if (msg0(?Id, app, "mainMenu")) |main_menu| {
                        if (menuItemWithId(main_menu, entry.id)) |item| {
                            self.handleMenuAction(item);
                            app_ok = pluginCommandOk(host, self.alloc, entry);
                        }
                    }
                } else if (entry.location == .tray and !tray_ok) {
                    if (self.status_item != null) {
                        // v1.0.1-e：attach_window 模式不挂 statusItem.menu，菜单由 tray_menu 自持
                        const tray_menu_obj: ?Id = if (self.trayAttachEnabled())
                            self.tray_menu
                        else
                            msg0(?Id, self.status_item.?, "menu");
                        if (tray_menu_obj) |tray_menu| {
                            if (menuItemWithId(tray_menu, entry.id)) |item| {
                                self.handleMenuAction(item);
                                tray_ok = pluginCommandOk(host, self.alloc, entry);
                            }
                        }
                    }
                }
            }
            self.waitForPluginMenuWorkers();
            log.print("[plugin-menu] platform=macos location=app ok={s}", .{boolStr(app_ok)});
            log.print("[plugin-menu] platform=macos location=tray ok={s}", .{boolStr(tray_ok)});
        }

        fn menuItemWithId(menu: Id, id: []const u8) ?Id {
            const count: c_ulong = msg0(c_ulong, menu, "numberOfItems");
            var i: c_ulong = 0;
            while (i < count) : (i += 1) {
                const item = objc.msgSend(*const fn (Id, Sel, c_ulong) callconv(.c) Id)(menu, objc.sel("itemAtIndex:"), i);
                const held = msg0(?Id, item, "representedObject") orelse continue;
                const cs = msg0(?[*:0]const u8, held, "UTF8String") orelse continue;
                if (std.mem.eql(u8, std.mem.span(cs), id)) return item;
            }
            return null;
        }

        fn pluginCommandOk(host: *plugin_host.Host, alloc: std.mem.Allocator, entry: plugin_host.MenuEntry) bool {
            const name = std.fmt.allocPrint(alloc, "{s}.{s}", .{ entry.plugin, entry.command }) catch return false;
            defer alloc.free(name);
            const result = host.invoke(alloc, name, "{}") catch return false;
            if (result) |value| alloc.free(value);
            return result != null;
        }

        const PluginMenuJob = struct {
            backend: *Self,
            command: []u8,
        };

        /// UI 线程只解析并复制命令；阻塞的 Host.invoke 交给 detached worker。
        fn dispatchPluginMenu(self: *Self, namespaced_id: []const u8) void {
            const host = self.plugins orelse return;
            const resolved = host.resolveMenuCommand(self.alloc, namespaced_id) catch |err| {
                log.print("[plugin-menu] resolve '{s}' failed: {s}", .{ namespaced_id, @errorName(err) });
                return;
            } orelse return;
            defer self.alloc.free(resolved);

            const command = self.alloc.dupe(u8, resolved) catch |err| {
                log.print("[plugin-menu] command copy failed: {s}", .{@errorName(err)});
                return;
            };
            const job = self.alloc.create(PluginMenuJob) catch |err| {
                self.alloc.free(command);
                log.print("[plugin-menu] worker allocation failed: {s}", .{@errorName(err)});
                return;
            };
            job.* = .{ .backend = self, .command = command };
            _ = self.plugin_menu_workers.fetchAdd(1, .acq_rel);
            const thread = std.Thread.spawn(.{ .stack_size = 512 * 1024 }, pluginMenuWorker, .{job}) catch |err| {
                _ = self.plugin_menu_workers.fetchSub(1, .acq_rel);
                self.alloc.free(command);
                self.alloc.destroy(job);
                log.print("[plugin-menu] worker spawn failed: {s}", .{@errorName(err)});
                return;
            };
            thread.detach();
        }

        fn pluginMenuWorker(job: *PluginMenuJob) void {
            const backend = job.backend;
            defer {
                backend.alloc.free(job.command);
                backend.alloc.destroy(job);
                _ = backend.plugin_menu_workers.fetchSub(1, .release);
            }
            const host = backend.plugins orelse return;
            const result = host.invoke(backend.alloc, job.command, "{}") catch |err| {
                log.print("[plugin-menu] command '{s}' failed: {s}", .{ job.command, @errorName(err) });
                return;
            };
            if (result) |value| backend.alloc.free(value);
        }

        fn waitForPluginMenuWorkers(self: *Self) void {
            while (self.plugin_menu_workers.load(.acquire) != 0) {
                sys.sleepMs(1);
            }
        }

        // ---- v0.4.7：托盘 / 通知 / 单实例 / 深链 / 热键 ----

        var g_inst: ?*Self = null;

        const probe_tray_items = [_]Config.MenuItem{
            .{ .label = "Probe", .id = "probe" },
            .{ .label = "-" },
        };

        fn setupTray(self: *Self, force: bool) void {
            self.tray_probe = force;
            const t: Config.Tray = config.tray orelse blk: {
                if (!force) return;
                break :blk .{ .menu = &probe_tray_items };
            };
            const bar = msg0(Id, objc.cls("NSStatusBar"), "systemStatusBar");
            const item = objc.msgSend(*const fn (Id, Sel, f64) callconv(.c) Id)(bar, objc.sel("statusItemWithLength:"), -1);
            if (msg0(?Id, item, "button")) |btn| {
                _ = msg1(void, btn, "setTitle:", objc.nsStringZ("\u{25cf}"));
                _ = msg1(void, btn, "setToolTip:", objc.nsString(t.tooltip.ptr, t.tooltip.len));
            }
            self.status_item = item;
            // v1.0.1-e：托盘挂窗（config.tray.attach_window）——左键 toggle 附着窗口、
            // 右键弹菜单；未配置 attach_window 时保留 NSStatusItem 默认菜单行为。
            if (config.tray) |tc| {
                if (tc.attach_window != null) {
                    if (msg0(?Id, item, "button")) |btn| {
                        _ = msg1(void, btn, "setTarget:", self.menuTarget());
                        _ = objc.msgSend(*const fn (Id, Sel, Sel) callconv(.c) void)(btn, objc.sel("setAction:"), objc.sel("trayAttachAction:"));
                        // NSEventMaskLeftMouseUp (1<<2) | NSEventMaskRightMouseUp (1<<4)
                        _ = msg1(void, btn, "sendActionOn:", @as(c_ulong, @intCast((1 << 2) | (1 << 4))));
                    }
                }
            }
            self.rebuildTrayMenu();
            log.print("[macos] tray created", .{});
        }

        /// 托盘菜单：config.tray.menu + Host .tray 条目；插件菜单变化时整树替换。
        fn rebuildTrayMenu(self: *Self) void {
            const item = self.status_item orelse return;
            var items: ?[]const Config.MenuItem = null;
            if (config.tray) |t| items = t.menu else if (self.tray_probe) items = &probe_tray_items;

            var entries: []plugin_host.MenuEntry = &.{};
            var entries_owned = false;
            if (self.pluginMenuEntries()) |owned| {
                entries = owned;
                entries_owned = true;
            } else |err| {
                log.print("[plugin-menu] tray registry read failed: {s}", .{@errorName(err)});
            }
            defer if (entries_owned) self.freePluginMenuEntries(entries);

            if (items == null and !hasPluginTrayEntries(entries)) {
                if (self.trayAttachEnabled()) {
                    self.tray_menu = null;
                } else {
                    _ = msg1(void, item, "setMenu:", @as(?Id, null));
                }
                return;
            }
            const menu = objc.allocInit(objc.cls("NSMenu"));
            if (items) |list| self.appendConfigMenu(menu, list, .tray_menu);
            self.appendPluginMenu(menu, entries, .tray, .tray_menu);
            if (self.trayAttachEnabled()) {
                // 左键 toggle / 右键手动弹菜单（同一 NSMenu 复用，插件重建后刷新引用）
                self.tray_menu = menu;
            } else {
                _ = msg1(void, item, "setMenu:", menu);
                self.tray_menu = null;
            }
            log.print("[macos] tray menu rebuilt ({d} plugin entries)", .{entries.len});
        }

        /// v1.0.1-e：config.tray.attach_window 是否启用（左键 toggle 附着窗口）。
        fn trayAttachEnabled(_: *Self) bool {
            return if (config.tray) |t| t.attach_window != null else false;
        }

        /// v1.0.1-e：托盘挂窗切换（由 label 找窗口，显示↔隐藏）。返回切换后的可见性；
        /// 找不到窗口返回 null（不崩）。冒烟用主窗口 label "main" 直接验证。
        fn toggleWindowByLabel(self: *Self, label: []const u8) ?bool {
            var win: ?Id = null;
            if (std.mem.eql(u8, label, self.main_label)) {
                if (self.window_ready) win = self.window;
            } else {
                for (self.wins.items) |it| {
                    if (std.mem.eql(u8, it.label, label)) {
                        win = it.win;
                        break;
                    }
                }
            }
            const w = win orelse {
                log.print("[macos] tray attach: no window with label '{s}'", .{label});
                return null;
            };
            const visible = msg0(bool, w, "isVisible");
            if (visible) {
                _ = msg1(void, w, "orderOut:", @as(?Id, null));
            } else {
                _ = msg1(void, w, "makeKeyAndOrderFront:", @as(?Id, null));
                _ = msg1(void, self.app, "activateIgnoringOtherApps:", true);
            }
            const now = !visible;
            log.print("[macos] tray attach toggle label={s} visible={s}", .{ label, boolStr(now) });
            return now;
        }

        fn notifyImpl(self: *Self, title: []const u8, body: []const u8) void {
            _ = self;
            const bundle = msg0(Id, objc.cls("NSBundle"), "mainBundle");
            if (msg0(?Id, bundle, "bundleIdentifier") == null) {
                log.print("[macos] notify skipped: no bundle identifier", .{});
                return;
            }
            const center = msg0(?Id, objc.cls("UNUserNotificationCenter"), "currentNotificationCenter") orelse return;
            const content = objc.allocInit(objc.cls("UNMutableNotificationContent"));
            _ = msg1(void, content, "setTitle:", objc.nsString(title.ptr, title.len));
            _ = msg1(void, content, "setBody:", objc.nsString(body.ptr, body.len));
            const req = objc.msgSend(*const fn (Id, Sel, Id, Id, ?Id) callconv(.c) ?Id)(
                objc.cls("UNNotificationRequest"),
                objc.sel("requestWithIdentifier:content:trigger:"),
                objc.nsStringZ("zilt"),
                content,
                @as(?Id, null),
            ) orelse return;
            _ = msg1(void, center, "addNotificationRequest:withCompletionHandler:", req);
        }

        /// 单实例锁：~/Library/Application Support/<app_id>/zilt.lock（flock，进程退出即释放）。
        /// v0.5.8 从 $TMPDIR 迁出——系统会清理临时目录里的旧文件，长跑应用的锁文件
        /// 被删后新实例重建一个再 flock 就会成功；应用数据目录按用户隔离且不清理。
        fn acquireSingleLock(self: *Self) bool {
            const root = self.appDataRoot() orelse return true;
            self.makeDirPath(root);
            defer self.alloc.free(root);
            const path = self.lockPath() orelse return true;
            defer self.alloc.free(path);
            const fd = open(path.ptr, 0x0202, @as(c_int, 0o644)); // O_RDWR|O_CREAT
            if (fd < 0) {
                log.print("[macos] single lock open failed errno={d} path={s}", .{ std.c._errno().*, path });
                return true;
            }
            if (flock(fd, 0x2 | 0x4) != 0) return false; // LOCK_EX|LOCK_NB
            self.lock_fd = fd;
            return true;
        }

        fn lockPath(self: *Self) ?[:0]u8 {
            const root = self.appDataRoot() orelse return null;
            defer self.alloc.free(root);
            return std.fmt.allocPrintSentinel(self.alloc, "{s}/zilt.lock", .{root}, 0) catch null;
        }

        /// 自检：换一个 open file description 再 flock，必须被自己持有的锁挡住
        ///（flock 按 open file description 互斥，同进程的另一个 fd 同样冲突）。
        fn singleLockHeld(self: *Self) bool {
            if (self.lock_fd < 0) return false;
            const path = self.lockPath() orelse return false;
            defer self.alloc.free(path);
            const fd = open(path.ptr, 0x0002); // O_RDWR
            if (fd < 0) return false;
            defer _ = close(fd);
            if (flock(fd, 0x2 | 0x4) == 0) {
                _ = flock(fd, 0x8); // LOCK_UN
                return false;
            }
            return true;
        }

        /// F_GETPATH：lock_fd 实际指向的文件（锁文件被删后重建时，这里会与 lockPath 不一致）
        fn lockFdPath(self: *Self, buf: []u8) ?[]const u8 {
            if (fcntl(self.lock_fd, 50, buf.ptr) != 0) return null;
            return std.mem.sliceTo(buf, 0);
        }

        /// 深链：从 NSProcessInfo.arguments 里抓首个匹配 scheme 的 URL（open <url> 启动时传入）
        fn captureDeepLink(self: *Self) void {
            if (config.deep_link == null) return;
            const pi = msg0(Id, objc.cls("NSProcessInfo"), "processInfo");
            const args = msg0(?Id, pi, "arguments") orelse return;
            const n: c_ulong = msg0(c_ulong, args, "count");
            var i: c_ulong = 1;
            while (i < n) : (i += 1) {
                const a = objc.msgSend(*const fn (Id, Sel, c_ulong) callconv(.c) Id)(args, objc.sel("objectAtIndex:"), i);
                const cs = msg0(?[*:0]const u8, a, "UTF8String") orelse continue;
                const sp = std.mem.span(cs);
                if (self.matchUrl(sp)) {
                    self.pending_url = self.alloc.dupe(u8, sp) catch null;
                    log.print("[macos] deep link captured", .{});
                    return;
                }
            }
        }

        fn matchUrl(self: *Self, u: []const u8) bool {
            _ = self;
            const sch = if (config.deep_link) |d| d.scheme else return false;
            if (u.len < sch.len + 3) return false;
            if (!std.mem.startsWith(u8, u, sch)) return false;
            return std.mem.startsWith(u8, u[scheme.len..], "://");
        }

        fn registerHotkeys(self: *Self) bool {
            const hks = config.hotkeys orelse return true;
            const target = GetApplicationEventTarget();
            var spec = EventTypeSpec{ .eventClass = 0x6b657962, .eventKind = 5 };
            _ = InstallEventHandler(target, hotkeyHandler, 1, &spec, null, null);
            g_inst = self;
            var ok: usize = 0;
            for (hks, 0..) |hk, i| {
                const code = keyCode(hk.key) orelse continue;
                var mods: u32 = 0;
                if (hk.ctrl) mods |= 0x1000;
                if (hk.alt) mods |= 0x0800;
                if (hk.shift) mods |= 0x0200;
                if (hk.win) mods |= 0x0100;
                var out: ?*anyopaque = null;
                const st = RegisterEventHotKey(code, mods, .{ .signature = 0x5a4c5448, .id = @intCast(i + 1) }, target, 0, &out);
                if (st == 0) ok += 1;
            }
            self.hotkey_ok = ok;
            return ok == hks.len;
        }

        fn hotkeyHandler(_: ?*anyopaque, ev: ?*anyopaque, _: ?*anyopaque) callconv(.c) i32 {
            const self = g_inst orelse return 0;
            var hk = EventHotKeyID{ .signature = 0, .id = 0 };
            if (GetEventParameter(ev, 0x2d2d2d2d, 0x686b6964, null, @sizeOf(EventHotKeyID), null, &hk) != 0) return 0;
            var id_str: []const u8 = "probe";
            if (hk.id != 99) {
                id_str = "unknown";
                if (config.hotkeys) |hks| {
                    const idx: usize = @intCast(hk.id);
                    if (idx >= 1 and idx <= hks.len) id_str = hks[idx - 1].id;
                }
            }
            var payload: [192]u8 = undefined;
            const json = std.fmt.bufPrint(&payload, "{{\"id\":\"{s}\"}}", .{id_str}) catch return 0;
            self.emitWindowEvent(0, "hotkey", json);
            return 0;
        }

        /// app/tray 菜单叶子点击：representedObject 是字符串 id（AppKit 持有）。
        fn onAppMenuAction(_: Id, _: Sel, sender: Id) callconv(.c) void {
            inst.handleMenuAction(sender);
        }

        fn onTrayMenuAction(_: Id, _: Sel, sender: Id) callconv(.c) void {
            inst.handleMenuAction(sender);
        }

        /// v1.0.1-e：statusItem.button 点击——左键 toggle attach_window 附着窗口，
        /// 右键弹出托盘菜单（同一 NSMenu 由 tray_menu 持有）。
        fn onTrayAttachAction(_: Id, _: Sel, _: Id) callconv(.c) void {
            const ev = msg0(?Id, inst.app, "currentEvent");
            var right = false;
            if (ev) |e| {
                const t: c_ulong = msg0(c_ulong, e, "type");
                right = (t == 3 or t == 4); // NSEventTypeRightMouseDown/Up
            }
            if (right) {
                if (inst.status_item) |si| {
                    if (inst.tray_menu) |menu| {
                        _ = msg1(void, si, "popUpStatusItemMenu:", menu);
                    }
                }
                return;
            }
            const label = if (config.tray) |t| (t.attach_window orelse return) else return;
            _ = inst.toggleWindowByLabel(label);
        }

        fn handleMenuAction(self: *Self, sender: Id) void {
            const held = msg0(?Id, sender, "representedObject") orelse return;
            const cs = msg0(?[*:0]const u8, held, "UTF8String") orelse return;
            const id = std.mem.span(cs);
            if (menu_model.isPluginMenuId(id)) {
                self.dispatchPluginMenu(id);
                return;
            }
            const id_json = std.json.Stringify.valueAlloc(self.alloc, id, .{}) catch return;
            defer self.alloc.free(id_json);
            const payload = std.fmt.allocPrint(self.alloc, "{{\"id\":{s}}}", .{id_json}) catch return;
            defer self.alloc.free(payload);
            log.print("[menu] -> {s}", .{id});
            self.emitWindowEvent(0, "menu", payload);
        }

        const DownloadRec = struct { id: u64, dl: Id };

        /// ObjC block 布局前四字段定长，invoke 在偏移 24；拿它当函数指针调。
        const BlockLayout = extern struct { isa: ?*anyopaque, flags: u32, reserved: u32, invoke: ?*const anyopaque, descriptor: ?*anyopaque };

        fn blockCallId(block: ?*anyopaque, arg: Id) void {
            const b = block orelse return;
            const blk: *BlockLayout = @ptrCast(@alignCast(b));
            const iv = blk.invoke orelse return;
            const f: *const fn (?*anyopaque, Id) callconv(.c) void = @ptrCast(@alignCast(iv));
            f(b, arg);
        }

        fn blockCallLong(block: ?*anyopaque, arg: c_long) void {
            const b = block orelse return;
            const blk: *BlockLayout = @ptrCast(@alignCast(b));
            const iv = blk.invoke orelse return;
            const f: *const fn (?*anyopaque, c_long) callconv(.c) void = @ptrCast(@alignCast(iv));
            f(b, arg);
        }

        fn findDownload(self: *Self, dl: Id) ?u64 {
            for (self.downloads.items) |rec| {
                if (@intFromPtr(rec.dl) == @intFromPtr(dl)) return rec.id;
            }
            return null;
        }

        fn onNavBecameDownload(_: Id, _: Sel, _: Id, dl: Id) callconv(.c) void {
            _ = msg1(void, dl, "setDelegate:", msg0(Id, objc.cls("ZiltDownloadDelegate"), "new"));
            inst.download_seq += 1;
            inst.downloads.append(inst.alloc, .{ .id = inst.download_seq, .dl = dl }) catch {};
            var payload: [64]u8 = undefined;
            if (std.fmt.bufPrint(&payload, "{{\"id\":{d}}}", .{inst.download_seq})) |js| {
                inst.emitWindowEvent(0, "downloadStarted", js);
            } else |_| {}
            log.print("[macos] download started id={d}", .{inst.download_seq});
        }

        fn onDecideDestination(_: Id, _: Sel, _: Id, _: Id, name: Id, handler: ?*anyopaque) callconv(.c) void {
            const tmp = std.c.getenv("TMPDIR") orelse "/tmp";
            var nm_buf: [256]u8 = undefined;
            var nm: []const u8 = "zilt-download.bin";
            if (msg0(?[*:0]const u8, name, "UTF8String")) |cs| nm = std.mem.span(cs);
            if (nm.len > 200) nm = nm[0..200];
            const raw = std.fmt.bufPrint(&nm_buf, "{s}zilt-dl-{s}", .{ std.mem.span(tmp), nm }) catch return blockCallId(handler, objc.nsStringZ("/tmp/zilt-download.bin"));
            nm_buf[raw.len] = 0;
            const path = nm_buf[0..raw.len :0];
            const url = objc.msgSend(*const fn (Class, Sel, Id) callconv(.c) Id)(objc.cls("NSURL"), objc.sel("fileURLWithPath:"), objc.nsString(path.ptr, raw.len));
            blockCallId(handler, url);
            log.print("[macos] download destination {s}", .{path});
        }

        fn onDownloadFinished(_: Id, _: Sel, dl: Id) callconv(.c) void {
            if (inst.findDownload(dl)) |id| {
                var payload: [64]u8 = undefined;
                if (std.fmt.bufPrint(&payload, "{{\"id\":{d}}}", .{id})) |js| {
                    inst.emitWindowEvent(0, "downloadFinished", js);
                } else |_| {}
            }
        }

        fn onDownloadFailed(_: Id, _: Sel, dl: Id, err: Id) callconv(.c) void {
            _ = err;
            if (inst.findDownload(dl)) |id| {
                var payload: [64]u8 = undefined;
                if (std.fmt.bufPrint(&payload, "{{\"id\":{d}}}", .{id})) |js| {
                    inst.emitWindowEvent(0, "downloadFailed", js);
                } else |_| {}
            }
        }

        /// WKPermissionDecision：0 prompt / 1 grant / 2 deny。本应用是本地壳，默认授予。
        fn onMediaCapturePermission(_: Id, _: Sel, _: Id, _: Id, _: Id, ty: c_long, handler: ?*anyopaque) callconv(.c) void {
            blockCallLong(handler, 1);
            var payload: [64]u8 = undefined;
            if (std.fmt.bufPrint(&payload, "{{\"type\":{d},\"granted\":true}}", .{ty})) |js| {
                inst.emitWindowEvent(0, "mediaPermission", js);
            } else |_| {}
        }

        /// v1.0.1-c：application:openFiles: (NSApplication *, NSArray<NSString *> *) →
        /// `openFiles` 事件 {files:[绝对路径,...]}（与 Linux deepLink.files 语义一致）。
        fn onOpenFiles(_: Id, _: Sel, _: Id, files: Id) callconv(.c) void {
            const n: c_ulong = msg0(c_ulong, files, "count");
            var buf: std.ArrayListUnmanaged(u8) = .empty;
            defer buf.deinit(inst.alloc);
            buf.appendSlice(inst.alloc, "{\"files\":[") catch return;
            var count: usize = 0;
            var i: c_ulong = 0;
            while (i < n) : (i += 1) {
                const f = objc.msgSend(*const fn (Id, Sel, c_ulong) callconv(.c) Id)(files, objc.sel("objectAtIndex:"), i);
                const cs = msg0(?[*:0]const u8, f, "UTF8String") orelse continue;
                const q = std.json.Stringify.valueAlloc(inst.alloc, std.mem.span(cs), .{}) catch continue;
                defer inst.alloc.free(q);
                if (count != 0) buf.append(inst.alloc, ',') catch return;
                buf.appendSlice(inst.alloc, q) catch return;
                count += 1;
            }
            buf.appendSlice(inst.alloc, "]}") catch return;
            if (count == 0) return;
            log.print("[macos] openFiles count={d}", .{count});
            inst.emitWindowEvent(0, "openFiles", buf.items);
        }

        fn onDragEntered(_: Id, _: Sel, _: Id) callconv(.c) c_ulong {
            return 1; // NSDragOperationCopy
        }

        fn onDragExited(_: Id, _: Sel, _: Id) callconv(.c) void {
            inst.emitWindowEvent(0, "dragOver", "{{\"kind\":\"leave\"}}");
        }

        fn onPerformDrag(_: Id, _: Sel, sender: Id) callconv(.c) bool {
            const pb: Id = msg0(Id, sender, "draggingPasteboard");
            const cls_arr = objc.msgSend(*const fn (Class, Sel, Id) callconv(.c) Id)(objc.cls("NSArray"), objc.sel("arrayWithObject:"), objc.cls("NSURL"));
            const urls = objc.msgSend(*const fn (Id, Sel, Id, ?Id) callconv(.c) ?Id)(pb, objc.sel("readObjectsForClasses:options:"), cls_arr, @as(?Id, null)) orelse return false;
            const n: c_ulong = msg0(c_ulong, urls, "count");
            if (n == 0) return false;
            var list: std.ArrayListUnmanaged(u8) = .empty;
            defer list.deinit(inst.alloc);
            list.append(inst.alloc, '{') catch return false;
            list.appendSlice(inst.alloc, "\"paths\":[") catch return false;
            var i: c_ulong = 0;
            while (i < n) : (i += 1) {
                const u = objc.msgSend(*const fn (Id, Sel, c_ulong) callconv(.c) Id)(urls, objc.sel("objectAtIndex:"), i);
                const cs = msg0(?[*:0]const u8, u, "path") orelse continue;
                const pth = std.mem.span(cs);
                if (i != 0) list.append(inst.alloc, ',') catch return false;
                list.append(inst.alloc, '"') catch return false;
                list.appendSlice(inst.alloc, pth) catch return false;
                list.append(inst.alloc, '"') catch return false;
            }
            list.appendSlice(inst.alloc, "]}") catch return false;
            inst.emitWindowEvent(0, "filesDropped", list.items);
            return true;
        }

        fn notifyEntry(backend: *anyopaque, title: []const u8, body: []const u8) void {
            const self: *Self = @ptrCast(@alignCast(backend));
            self.notifyImpl(title, body);
        }

        // ---- v0.4.7 桌面集成：剪贴板 / 原生对话框 ----

        fn clipboardWrite(self: *Self, text: []const u8) bool {
            _ = self;
            const pb = msg0(Id, objc.cls("NSPasteboard"), "generalPasteboard");
            _ = msg0(c_long, pb, "clearContents");
            return objc.msgSend(*const fn (Id, Sel, Id, Id) callconv(.c) bool)(
                pb,
                objc.sel("setString:forType:"),
                objc.nsString(text.ptr, text.len),
                objc.nsStringZ("public.utf8-plain-text"),
            );
        }

        fn clipboardRead(self: *Self, alloc: std.mem.Allocator) ?[]u8 {
            _ = self;
            const pb = msg0(Id, objc.cls("NSPasteboard"), "generalPasteboard");
            const str = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) ?Id)(
                pb, objc.sel("stringForType:"), objc.nsStringZ("public.utf8-plain-text"),
            ) orelse return null;
            const cs = msg0(?[*:0]const u8, str, "UTF8String") orelse return null;
            return alloc.dupe(u8, std.mem.span(cs)) catch null;
        }

        fn applyFilters(panel: Id, filters: []const ipc.Filter) void {
            if (filters.len == 0) return;
            const arr = objc.allocInit(objc.cls("NSMutableArray"));
            for (filters) |f| {
                var ext = f.pattern;
                if (std.mem.lastIndexOfScalar(u8, ext, '*')) |k| ext = ext[k + 1 ..];
                if (std.mem.startsWith(u8, ext, ".")) ext = ext[1..];
                if (ext.len == 0) continue;
                _ = msg1(void, arr, "addObject:", objc.nsString(ext.ptr, ext.len));
            }
            if (msg0(c_ulong, arr, "count") == 0) return;
            _ = msg1(void, panel, "setAllowedFileTypes:", arr);
        }

        fn panelPath(alloc: std.mem.Allocator, panel: Id) !?[]u8 {
            const url = msg0(?Id, panel, "URL") orelse return null;
            const pz = msg0(?Id, url, "path") orelse return null;
            const cs = msg0(?[*:0]const u8, pz, "UTF8String") orelse return null;
            return try alloc.dupe(u8, std.mem.span(cs));
        }

        /// 原生对话框（NSAlert / NSOpenPanel / NSSavePanel）。会阻塞，冒烟不调用。
        fn runDialog(self: *Self, alloc: std.mem.Allocator, req: ipc.DialogRequest) anyerror!ipc.DialogResponse {
            _ = self;
            switch (req) {
                .message_box => |o| {
                    const alert = objc.allocInit(objc.cls("NSAlert"));
                    _ = msg1(void, alert, "setMessageText:", objc.nsString(o.text.ptr, o.text.len));
                    if (o.caption.len != 0) {
                        _ = msg1(void, alert, "setInformativeText:", objc.nsString(o.caption.ptr, o.caption.len));
                    }
                    const r: c_long = msg0(c_long, alert, "runModal");
                    const idx = r - 1000; // NSAlertFirstButtonReturn
                    return .{ .button = switch (idx) {
                        0 => .ok,
                        1 => .cancel,
                        2 => .yes,
                        else => .no,
                    } };
                },
                .save_file => |o| {
                    const panel = msg0(Id, objc.cls("NSSavePanel"), "savePanel");
                    if (o.title.len != 0) _ = msg1(void, panel, "setTitle:", objc.nsString(o.title.ptr, o.title.len));
                    if (o.default_name.len != 0) {
                        _ = msg1(void, panel, "setNameFieldStringValue:", objc.nsString(o.default_name.ptr, o.default_name.len));
                    }
                    applyFilters(panel, o.filters);
                    if (msg0(c_long, panel, "runModal") != 1) return .{ .path = null };
                    return .{ .path = try panelPath(alloc, panel) };
                },
                .open_file => |o| {
                    const panel = msg0(Id, objc.cls("NSOpenPanel"), "openPanel");
                    _ = msg1(void, panel, "setCanChooseFiles:", true);
                    _ = msg1(void, panel, "setCanChooseDirectories:", false);
                    _ = msg1(void, panel, "setAllowsMultipleSelection:", false);
                    if (o.title.len != 0) _ = msg1(void, panel, "setTitle:", objc.nsString(o.title.ptr, o.title.len));
                    applyFilters(panel, o.filters);
                    if (msg0(c_long, panel, "runModal") != 1) return .{ .path = null };
                    return .{ .path = try panelPath(alloc, panel) };
                },
                .pick_folder => |o| {
                    const panel = msg0(Id, objc.cls("NSOpenPanel"), "openPanel");
                    _ = msg1(void, panel, "setCanChooseFiles:", false);
                    _ = msg1(void, panel, "setCanChooseDirectories:", true);
                    if (o.title.len != 0) _ = msg1(void, panel, "setTitle:", objc.nsString(o.title.ptr, o.title.len));
                    if (msg0(c_long, panel, "runModal") != 1) return .{ .path = null };
                    return .{ .path = try panelPath(alloc, panel) };
                },
                .pick_files => |o| {
                    const panel = msg0(Id, objc.cls("NSOpenPanel"), "openPanel");
                    _ = msg1(void, panel, "setCanChooseFiles:", true);
                    _ = msg1(void, panel, "setAllowsMultipleSelection:", true);
                    if (o.title.len != 0) _ = msg1(void, panel, "setTitle:", objc.nsString(o.title.ptr, o.title.len));
                    applyFilters(panel, o.filters);
                    if (msg0(c_long, panel, "runModal") != 1) return .{ .paths = null };
                    const urls = msg0(?Id, panel, "URLs") orelse return .{ .paths = null };
                    const n: c_ulong = msg0(c_ulong, urls, "count");
                    var list = try alloc.alloc([]u8, n);
                    var filled: usize = 0;
                    var i: c_ulong = 0;
                    while (i < n) : (i += 1) {
                        const u = objc.msgSend(*const fn (Id, Sel, c_ulong) callconv(.c) Id)(urls, objc.sel("objectAtIndex:"), i);
                        const pz = msg0(?Id, u, "path") orelse continue;
                        const cs = msg0(?[*:0]const u8, pz, "UTF8String") orelse continue;
                        list[filled] = try alloc.dupe(u8, std.mem.span(cs));
                        filled += 1;
                    }
                    if (filled == 0) return .{ .paths = null };
                    return .{ .paths = try alloc.realloc(list, filled) };
                },
                .pick_color, .pick_font => return error.DialogNotAvailable,
            }
        }

        fn clipWriteEntry(backend: *anyopaque, text: []const u8) bool {
            const self: *Self = @ptrCast(@alignCast(backend));
            return self.clipboardWrite(text);
        }

        fn clipReadEntry(backend: *anyopaque, alloc: std.mem.Allocator) ?[]u8 {
            const self: *Self = @ptrCast(@alignCast(backend));
            return self.clipboardRead(alloc);
        }

        fn dialogEntry(backend: *anyopaque, alloc: std.mem.Allocator, req: ipc.DialogRequest) anyerror!ipc.DialogResponse {
            const self: *Self = @ptrCast(@alignCast(backend));
            return self.runDialog(alloc, req);
        }

        // ------------------------------------------------------------------
        // v0.7.6：插件宿主（fs/http 代理 + 事件面 + 冒烟探针）
        // ------------------------------------------------------------------

        fn initPlugins(self: *Self) void {
            if (config.plugins.len == 0) return;
            const host = self.alloc.create(plugin_host.Host) catch return;
            host.* = .{ .alloc = self.alloc, .opts = .{
                .sources = config.plugins,
                .deny_commands = config.security.deny_commands,
                .emit_event = pluginEmitEvent,
                .emit_user = self,
                // v0.8.2：Host 菜单注册表变化（loadAll 时 self.plugins 尚未赋值 → 只置脏）
                .menu_changed_fn = pluginMenuChanged,
                .menu_user = self,
                .exec_fs_fn = pluginFsExec,
                .exec_fs_user = self,
                .exec_http_fn = pluginHttpExec,
                .exec_http_user = self,
                // v0.7.7：插件日志/状态快照落 <appData>（~/Library/Application Support/<app_id>）
                .app_data_root = self.appDataRoot(),
                // v0.8.0：沙箱（auto → sandbox-exec 若存在，否则 cooperative）
                .sandbox_mode = config.plugin_sandbox,
                .sandbox_available = plugin_sandbox.detect(),
                .js_runtime_path = plugin_host.jsRuntimeEnvOverride(self.alloc),
                .permission_policy = config.plugin_permissions,
            } };
            host.loadAll();
            self.plugins = host;
            // loadAll 的首轮通知发生在 self.plugins 赋值前，此处补一次完整重建。
            self.plugin_menu_dirty.store(true, .release);
            self.rebuildPluginMenus();
            if (self.smoke_ms != 0) self.runPluginMenuProbe();
        }

        fn stopPlugins(self: *Self) void {
            self.waitForPluginMenuWorkers();
            if (self.plugins) |h| {
                h.deinit();
                self.alloc.destroy(h);
                self.plugins = null;
            }
        }

        fn pluginRouteEntry(backend: *anyopaque, window_id: u32, alloc: std.mem.Allocator, method: []const u8, args_json: []const u8) anyerror!?[]u8 {
            _ = window_id;
            const self: *Self = @ptrCast(@alignCast(backend));
            const h = self.plugins orelse return null;
            return h.invoke(alloc, method, args_json);
        }

        /// v0.7.7/v0.8.1：`__zilt.plugins` 转发到宿主（status/restart/permissions.*）。
        fn pluginsApiEntry(backend_ptr: *anyopaque, alloc: std.mem.Allocator, action: []const u8, args_json: ?[]const u8) anyerror![]u8 {
            const self: *Self = @ptrCast(@alignCast(backend_ptr));
            const h = self.plugins orelse {
                if (std.mem.eql(u8, action, "settings") or std.mem.eql(u8, action, "setSetting")) return error.PluginsNotAvailable;
                return alloc.dupe(u8, if (std.mem.eql(u8, action, "status")) "[]" else "false");
            };
            if (std.mem.eql(u8, action, "status")) return h.statusJson(alloc);
            if (std.mem.eql(u8, action, "permissions.list")) return h.aclJson(alloc);
            var parsed = if (args_json) |j| std.json.parseFromSlice(std.json.Value, alloc, j, .{}) catch null else null;
            defer if (parsed) |*p| p.deinit();
            const obj: ?std.json.ObjectMap = if (parsed) |p| (if (p.value == .object) p.value.object else null) else null;
            if (std.mem.eql(u8, action, "settings")) {
                const name = strField(obj, "name") orelse return error.MissingName;
                return h.settingsJson(alloc, name);
            }
            if (std.mem.eql(u8, action, "setSetting")) {
                const name = strField(obj, "name") orelse return error.MissingName;
                const key = strField(obj, "key") orelse return error.MissingKey;
                const value = strField(obj, "value") orelse return error.MissingValue;
                return h.setSettingJson(alloc, name, key, value);
            }
            if (std.mem.eql(u8, action, "restart")) {
                const ok = if (obj) |o| (if (o.get("name")) |v| (if (v == .string) h.restart(v.string) else false) else false) else false;
                return alloc.dupe(u8, if (ok) "true" else "false");
            }
            if (std.mem.eql(u8, action, "permissions.respond")) {
                const id = numField(obj, "id") orelse 0;
                const allow = boolField(obj, "allow");
                const remember = boolField(obj, "remember");
                return alloc.dupe(u8, if (h.respondPermission(id, allow, remember)) "true" else "false");
            }
            if (std.mem.eql(u8, action, "permissions.grant") or std.mem.eql(u8, action, "permissions.revoke")) {
                const plugin = strField(obj, "plugin") orelse return alloc.dupe(u8, "false");
                const kind = plugin_acl.Kind.fromString(strField(obj, "kind") orelse "") orelse return alloc.dupe(u8, "false");
                const pattern = strField(obj, "pattern") orelse return alloc.dupe(u8, "false");
                if (std.mem.eql(u8, action, "permissions.grant")) h.applyGrant(plugin, kind, pattern) else h.revokeGrant(plugin, kind, pattern);
                return h.aclJson(alloc);
            }
            return error.UnknownPluginsAction;
        }

        fn strField(o: ?std.json.ObjectMap, key: []const u8) ?[]const u8 {
            const om = o orelse return null;
            const v = om.get(key) orelse return null;
            return if (v == .string) v.string else null;
        }

        fn numField(o: ?std.json.ObjectMap, key: []const u8) ?u32 {
            const om = o orelse return null;
            const v = om.get(key) orelse return null;
            return if (v == .integer and v.integer >= 0) @intCast(v.integer) else null;
        }

        fn boolField(o: ?std.json.ObjectMap, key: []const u8) bool {
            const om = o orelse return false;
            const v = om.get(key) orelse return false;
            return v == .bool and v.bool;
        }

        /// 插件事件（reader 线程）→ JS `pluginEvent`（{event,payload}；deliver 内部转主线程）。
        fn pluginEmitEvent(user: ?*anyopaque, event_name: []const u8, payload_json: []const u8) void {
            const self: *Self = @ptrCast(@alignCast(user orelse return));
            const event_json = std.json.Stringify.valueAlloc(self.alloc, event_name, .{}) catch return;
            defer self.alloc.free(event_json);
            const payload = std.fmt.allocPrint(
                self.alloc,
                "{{\"event\":{s},\"payload\":{s}}}",
                .{ event_json, payload_json },
            ) catch return;
            defer self.alloc.free(payload);
            const msg = ipc.encodeEvent(self.alloc, "pluginEvent", payload) catch return;
            defer self.alloc.free(msg);
            self.deliver(0, msg);
        }

        /// 插件 fs 代理的 scope 根（macOS 目录约定；storage_root 来自 initStorage）。
        fn pluginScopeRoot(self: *Self, scope: fs_api.Scope, alloc: std.mem.Allocator) ?[]u8 {
            const home_z = std.c.getenv("HOME") orelse return null;
            const home = std.mem.span(home_z);
            if (home.len == 0) return null;
            return switch (scope) {
                .app_data, .app_config => {
                    const root = self.storage_root orelse return null;
                    return alloc.dupe(u8, root) catch null;
                },
                .app_cache => std.fmt.allocPrint(alloc, "{s}/Library/Caches/{s}", .{ home, config.app_id }) catch null,
                .home => alloc.dupe(u8, home) catch null,
                .desktop => std.fmt.allocPrint(alloc, "{s}/Desktop", .{home}) catch null,
                .documents => std.fmt.allocPrint(alloc, "{s}/Documents", .{home}) catch null,
                .downloads => std.fmt.allocPrint(alloc, "{s}/Downloads", .{home}) catch null,
                .pictures => std.fmt.allocPrint(alloc, "{s}/Pictures", .{home}) catch null,
                .videos => std.fmt.allocPrint(alloc, "{s}/Movies", .{home}) catch null,
                .temp => blk: {
                    if (std.c.getenv("TMPDIR")) |tmp| {
                        const tv = std.mem.span(tmp);
                        if (tv.len > 0) break :blk alloc.dupe(u8, tv) catch null;
                    }
                    break :blk alloc.dupe(u8, "/tmp") catch null;
                },
                .exe => null,
            };
        }

        /// zilt/fs 宿主代理执行（插件 reader 线程调用；per-call Io.Threaded）。
        fn pluginFsExec(user: ?*anyopaque, alloc: std.mem.Allocator, req: *const plugin_host.FsRequest) plugin_host.FsOut {
            const self: *Self = @ptrCast(@alignCast(user orelse return .{ .failure = .io_failed }));
            const root = self.pluginScopeRoot(req.scope, alloc) orelse return .{ .failure = .scope_unavailable };
            defer alloc.free(root);
            const path = fs_api.joinChecked(alloc, root, req.path) catch return .{ .failure = .io_failed };
            defer alloc.free(path);
            var threaded: std.Io.Threaded = .init(alloc, .{});
            const io = threaded.io();
            const limits = fs_api.Limits{};
            switch (req.op) {
                .write => {
                    if (std.fs.path.dirname(path)) |dir| self.makeDirPath(dir);
                    // v0.7.8：append=定位到末尾追加；否则整文件覆盖
                    if (req.append) {
                        var f = std.Io.Dir.cwd().createFile(io, path, .{ .truncate = false }) catch
                            return .{ .failure = .io_failed };
                        defer f.close(io);
                        const end = f.stat(io) catch return .{ .failure = .io_failed };
                        f.writePositionalAll(io, req.data, end.size) catch return .{ .failure = .io_failed };
                    } else {
                        std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = req.data }) catch
                            return .{ .failure = .io_failed };
                    }
                    return .{ .written = req.data.len };
                },
                .read => {
                    const st = std.Io.Dir.cwd().statFile(io, path, .{}) catch return .{ .failure = .not_found };
                    if (st.kind == .directory) return .{ .failure = .not_found };
                    // v0.7.8：范围读（offset/len）——流式读按 chunk 反复调用，内存有界
                    if (req.offset != 0 or req.len != null) {
                        if (req.offset >= st.size) return .{ .data = "" };
                        const avail = st.size - req.offset;
                        const want: usize = if (req.len) |l| @intCast(@min(@as(u64, l), avail)) else @intCast(avail);
                        if (want > limits.max_read) return .{ .failure = .too_large };
                        var f = std.Io.Dir.cwd().openFile(io, path, .{}) catch return .{ .failure = .not_found };
                        defer f.close(io);
                        const buf = alloc.alloc(u8, want) catch return .{ .failure = .too_large };
                        const n = f.readPositionalAll(io, buf, req.offset) catch return .{ .failure = .io_failed };
                        return .{ .data = buf[0..n] };
                    }
                    if (st.size > limits.max_read) return .{ .failure = .too_large };
                    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(limits.max_read)) catch
                        return .{ .failure = .io_failed };
                    return .{ .data = bytes };
                },
                .list => {
                    var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch
                        return .{ .failure = .not_found };
                    defer dir.close(io);
                    var list: std.ArrayListUnmanaged(plugin_host.FsEntry) = .empty;
                    var it = dir.iterate();
                    while (it.next(io) catch return .{ .failure = .io_failed }) |entry| {
                        if (std.mem.eql(u8, entry.name, ".") or std.mem.eql(u8, entry.name, "..")) continue;
                        const is_dir = entry.kind == .directory;
                        var size: u64 = 0;
                        if (!is_dir) {
                            const full = std.fmt.allocPrint(alloc, "{s}/{s}", .{ path, entry.name }) catch
                                return .{ .failure = .io_failed };
                            defer alloc.free(full);
                            size = if (std.Io.Dir.cwd().statFile(io, full, .{})) |s| s.size else |_| 0;
                        }
                        const name = alloc.dupe(u8, entry.name) catch return .{ .failure = .io_failed };
                        list.append(alloc, .{ .name = name, .dir = is_dir, .size = size }) catch {
                            alloc.free(name);
                            return .{ .failure = .io_failed };
                        };
                    }
                    const entries = list.toOwnedSlice(alloc) catch return .{ .failure = .io_failed };
                    return .{ .entries = entries };
                },
                .stat => {
                    const st = std.Io.Dir.cwd().statFile(io, path, .{}) catch return .{ .failure = .not_found };
                    const is_dir = st.kind == .directory;
                    return .{ .stat = .{ .dir = is_dir, .size = if (is_dir) 0 else st.size } };
                },
            }
        }

        /// zilt/http 宿主代理执行（NSURLConnection 同步；deprecated 但无 block 依赖）。
        /// v0.7.6 macOS 限制：响应体下载完成后才按 8 MiB 校验。
        fn pluginHttpExec(user: ?*anyopaque, alloc: std.mem.Allocator, req: *const plugin_host.HttpRequest) plugin_host.HttpResponse {
            _ = user;
            const pool = objc.objc_autoreleasePoolPush();
            defer objc.objc_autoreleasePoolPop(pool);

            const ns_url = msg1(Id, objc.cls("NSURL"), "URLWithString:", objc.nsString(req.url.ptr, req.url.len));
            if (@intFromPtr(ns_url) == 0) return .{ .failure = .unsupported };
            const req_alloc = msg0(Id, objc.cls("NSMutableURLRequest"), "alloc");
            const nreq = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) Id)(
                req_alloc,
                objc.sel("initWithURL:"),
                ns_url,
            );
            const method_name = plugin_host.httpMethodName(req.method);
            msg1(void, nreq, "setHTTPMethod:", objc.nsString(method_name.ptr, method_name.len));
            objc.msgSend(*const fn (Id, Sel, f64) callconv(.c) void)(
                nreq,
                objc.sel("setTimeoutInterval:"),
                @as(f64, @floatFromInt(req.timeout_ms)) / 1000.0,
            );
            for (req.headers) |h| {
                _ = objc.msgSend(*const fn (Id, Sel, Id, Id) callconv(.c) void)(
                    nreq,
                    objc.sel("setValue:forHTTPHeaderField:"),
                    objc.nsString(h.value.ptr, h.value.len),
                    objc.nsString(h.name.ptr, h.name.len),
                );
            }
            if (req.body.len > 0) msg1(void, nreq, "setHTTPBody:", objc.nsData(req.body.ptr, req.body.len));

            var resp: ?Id = null;
            var err: ?Id = null;
            const data = objc.msgSend(*const fn (Id, Sel, Id, *?Id, *?Id) callconv(.c) ?Id)(
                objc.cls("NSURLConnection"),
                objc.sel("sendSynchronousRequest:returningResponse:error:"),
                nreq,
                &resp,
                &err,
            );
            if (data == null) {
                if (err) |e| {
                    // NSURLErrorTimedOut = -1001
                    if (msg0(c_long, e, "code") == -1001) return .{ .failure = .timeout };
                }
                return .{ .failure = .io_failed };
            }
            const len: usize = @intCast(msg0(c_ulong, data.?, "length"));
            if (len > plugin_host.HTTP_MAX_BODY) return .{ .failure = .too_large };
            const out = alloc.alloc(u8, len) catch return .{ .failure = .too_large };
            if (len > 0) {
                const bytes_ptr = msg0(?*const anyopaque, data.?, "bytes") orelse return .{ .failure = .io_failed };
                @memcpy(out, @as([*]const u8, @ptrCast(bytes_ptr))[0..len]);
            }
            var status: u16 = 0;
            if (resp) |r| {
                const sc = msg0(c_long, r, "statusCode");
                if (sc > 0 and sc <= 65535) status = @intCast(sc);
            }
            return .{ .ok = .{ .status = status, .body = out } };
        }

        /// 冒烟探针：demo 插件回环 + hostFs 允许/拒绝（事件面与 Windows/Linux 共用核心）。
        fn runPluginProbe(self: *Self) bool {
            const h = self.plugins orelse return false;
            var arena = std.heap.ArenaAllocator.init(self.alloc);
            defer arena.deinit();
            const a = arena.allocator();

            const echo = (h.invoke(a, "demo.echo", "{\"msg\":\"macos-plugin\"}") catch return false) orelse return false;
            if (std.mem.indexOf(u8, echo, "macos-plugin") == null) return false;

            const w = (h.invoke(a, "demo.hostFs",
                "{\"op\":\"write\",\"scope\":\"appData\",\"path\":\"plugin-smoke/host-fs.txt\",\"data_b64\":\"bWFjb3MtZnM=\"}") catch return false) orelse return false;
            if (std.mem.indexOf(u8, w, "\"written\":8") == null) return false;

            const r = (h.invoke(a, "demo.hostFs",
                "{\"op\":\"read\",\"scope\":\"appData\",\"path\":\"plugin-smoke/host-fs.txt\"}") catch return false) orelse return false;
            if (std.mem.indexOf(u8, r, "bWFjb3MtZnM=") == null) return false;

            const deny = (h.invoke(a, "demo.hostFs",
                "{\"op\":\"read\",\"scope\":\"documents\",\"path\":\"x.txt\"}") catch return false) orelse return false;
            if (std.mem.indexOf(u8, deny, "ScopeDenied") == null) return false;

            const esc = (h.invoke(a, "demo.hostFs",
                "{\"op\":\"read\",\"scope\":\"appData\",\"path\":\"../x\"}") catch return false) orelse return false;
            if (std.mem.indexOf(u8, esc, "PathEscape") == null) return false;
            return true;
        }

        fn emitEntry(backend: *anyopaque, window_id: u32, message_json: []const u8) void {
            const self: *Self = @ptrCast(@alignCast(backend));
            self.deliver(window_id, message_json);
        }

        fn quitEntry(backend: *anyopaque, code: u8) void {
            _ = code;
            const self: *Self = @ptrCast(@alignCast(backend));
            log.print("[macos] quit requested", .{});
            msg1(void, self.app, "terminate:", @as(?Id, null));
        }
    };
}

// ---------------------------------------------------------------------------
// ObjC 消息糖（按参数类型选签名，避免每处重复写 fn 指针类型）
// ---------------------------------------------------------------------------
fn msg0(comptime R: type, obj: Id, name: [*:0]const u8) R {
    return objc.msgSend(*const fn (Id, Sel) callconv(.c) R)(obj, objc.sel(name));
}

fn msg1(comptime R: type, obj: Id, name: [*:0]const u8, arg: anytype) R {
    return switch (@TypeOf(arg)) {
        Id, ?Id => objc.msgSend(*const fn (Id, Sel, @TypeOf(arg)) callconv(.c) R)(obj, objc.sel(name), arg),
        bool => objc.msgSend(*const fn (Id, Sel, bool) callconv(.c) R)(obj, objc.sel(name), arg),
        c_long => objc.msgSend(*const fn (Id, Sel, c_long) callconv(.c) R)(obj, objc.sel(name), arg),
        c_ulong => objc.msgSend(*const fn (Id, Sel, c_ulong) callconv(.c) R)(obj, objc.sel(name), arg),
        else => @compileError("msg1: unsupported arg type " ++ @typeName(@TypeOf(arg))),
    };
}

/// 返回 struct 的消息：Apple x86_64 ABI 对 >16 字节的 struct 走 stret
/// （objc_msgSend_stret，返回值经首参指针带回），arm64 走普通 objc_msgSend。
fn structMsg(comptime T: type, obj: Id, name: [*:0]const u8) T {
    if (builtin.cpu.arch == .x86_64) {
        var out: T = undefined;
        objc.msgSendStret(*const fn (*T, Id, Sel) callconv(.c) void)(&out, obj, objc.sel(name));
        return out;
    }
    return objc.msgSend(*const fn (Id, Sel) callconv(.c) T)(obj, objc.sel(name));
}

/// 取方法实现的裸指针（class_addMethod 需要）。入参必须是**函数指针**
/// （`&onXxx`），直接转型——此前 `@ptrCast(&f)` 取到的是「指针的指针」，
/// WebKit 一调用 IMP 就 Bus error（CI 45023844762 实测）。
fn imp(comptime f: anytype) *const anyopaque {
    return @ptrCast(f);
}

/// 0.17 的 std.atomic.Mutex 只有 tryLock（无阻塞 lock）——队列极短，自旋足够。
fn lockSpin(m: *std.atomic.Mutex) void {
    while (!m.tryLock()) std.atomic.spinLoopHint();
}

/// 类对象是否响应指定 selector（类方法）。
fn classResponds(cls: Class, sel: Sel) bool {
    return objc.msgSend(*const fn (Class, Sel, Sel) callconv(.c) bool)(cls, objc.sel("respondsToSelector:"), sel);
}

/// v1.0.1-e：全局 no-op block（手搓 Block ABI 的最小安全形态）。
/// 仅用于 `WKWebsiteDataStore` 的删除/清理异步 completion——系统对全局 block 的
/// `Block_copy` 原样返回（不访问 descriptor），回调时调用 invoke 空函数后丢弃。
/// 这是本仓库唯一自建 block 的位置；不用于任何需要读出结果/持有上下文的场景。
const BlockLiteral = extern struct {
    isa: ?*anyopaque,
    flags: c_int,
    reserved: c_int,
    invoke: ?*const anyopaque,
    descriptor: ?*const anyopaque,
};
extern "c" var _NSConcreteGlobalBlock: anyopaque;
fn noopBlockInvoke(_: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {}
fn noopBlock() *const BlockLiteral {
    const S = struct {
        var block: BlockLiteral = .{
            .isa = @ptrCast(&_NSConcreteGlobalBlock),
            .flags = 1 << 28, // BLOCK_IS_GLOBAL
            .reserved = 0,
            .invoke = @ptrCast(&noopBlockInvoke),
            .descriptor = null,
        };
    };
    return &S.block;
}

fn isMainThread() bool {
    return msg0(bool, objc.cls("NSThread"), "isMainThread");
}

/// 主线程 marshal 的接收者（懒创建，进程生命周期）。
fn mainQueueObject() Id {
    const S = struct {
        var obj: ?Id = null;
    };
    if (S.obj) |o| return o;
    const o = msg0(Id, objc.cls("ZiltMainQueue"), "new");
    S.obj = o;
    return o;
}

fn boolStr(v: bool) []const u8 {
    return if (v) "true" else "false";
}

fn env(name: [*:0]const u8) ?[]const u8 {
    const v = std.c.getenv(name) orelse return null;
    return std.mem.span(v);
}

/// updater.Fetcher 取数实现（std.http.Client；与 Linux updaterFetchLinux 同构，
/// 两平台共享同一套 updater 决策/验签逻辑）。per-call Io.Threaded，线程安全。
fn updaterFetchMacos(backend_ptr: *anyopaque, alloc: std.mem.Allocator, url: []const u8) anyerror![]u8 {
    _ = backend_ptr;
    var threaded: std.Io.Threaded = .init(alloc, .{});
    defer threaded.deinit();
    var client: std.http.Client = .{ .allocator = alloc, .io = threaded.io() };
    defer client.deinit();
    var aw: std.Io.Writer.Allocating = .init(alloc);
    defer aw.deinit();
    const result = try client.fetch(.{
        .location = .{ .url = url },
        .response_writer = &aw.writer,
    });
    if (result.status != .ok) {
        log.print("[updater] http {s} -> status {d}", .{ url, @intFromEnum(result.status) });
        return error.HttpRequestFailed;
    }
    return aw.toOwnedSlice();
}

/// v1.0.1-i：从 NSProcessInfo.arguments 提取重启 helper 目标（`--zilt-restart <target>`）。
/// 未命中返回 null（正常启动路径）。
fn restartHelperTarget() ?[]const u8 {
    const info = msg0(?Id, objc.cls("NSProcessInfo"), "processInfo") orelse return null;
    const args_arr = msg0(?Id, info, "arguments") orelse return null;
    const count: c_ulong = msg0(c_ulong, args_arr, "count");
    var i: c_ulong = 0;
    while (i + 1 < count) : (i += 1) {
        const s = objc.msgSend(*const fn (Id, Sel, c_ulong) callconv(.c) Id)(args_arr, objc.sel("objectAtIndex:"), i);
        const cs = msg0(?[*:0]const u8, s, "UTF8String") orelse continue;
        if (!std.mem.eql(u8, std.mem.span(cs), updater.restart_flag)) continue;
        const s2 = objc.msgSend(*const fn (Id, Sel, c_ulong) callconv(.c) Id)(args_arr, objc.sel("objectAtIndex:"), i + 1);
        const cs2 = msg0(?[*:0]const u8, s2, "UTF8String") orelse return null;
        return std.mem.span(cs2);
    }
    return null;
}

/// v1.0.1-i：分离拉起子进程（重启 helper；stdio 全忽略）。
fn spawnDetachedMacos(argv: []const []const u8) bool {
    if (argv.len == 0) return false;
    var threaded: std.Io.Threaded = .init(std.heap.page_allocator, .{});
    defer threaded.deinit();
    const child = std.process.spawn(threaded.io(), .{
        .argv = argv,
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
    }) catch |err| {
        log.print("[spawn] {s} failed: {s}", .{ argv[0], @errorName(err) });
        return false;
    };
    _ = child;
    return true;
}

/// v1.0.1-i：回滚已暂存的更新——`.app` 束（目录）用 `.zilt-old` 换回；裸二进制走单文件回滚。
fn rollbackStagedMacos(alloc: std.mem.Allocator, target: []const u8) bool {
    if (updater.appBundleRoot(target)) |bundle| {
        const old = std.fmt.allocPrint(alloc, "{s}.zilt-old", .{bundle}) catch return false;
        defer alloc.free(old);
        var threaded: std.Io.Threaded = .init(alloc, .{});
        defer threaded.deinit();
        const io = threaded.io();
        const cwd = std.Io.Dir.cwd();
        cwd.deleteTree(io, bundle) catch {};
        cwd.rename(old, cwd, bundle, io) catch return false;
        return true;
    }
    return updater.rollbackToBackup(alloc, target);
}

/// v1.0.1-i：macOS 重启接力 helper（对齐 Linux runRestartHelperLinux / Windows runRestartHelper）：
/// 等旧实例退出（ppid==1）→ 拉起 target 并观察 3s：
///   * 3s 内退出码 5（单实例转交滞后）→ 稍候重试，最多 5 次
///   * 3s 内非 0 退出 → rollbackStagedMacos 回滚并重拉旧版
///   * 存活 ≥3s → 视为健康退出（子进程由 launchd 收养）
fn runRestartHelperMacos(target: []const u8) void {
    log.print("[updater] restart helper: waiting for old instance to exit", .{});
    var threaded: std.Io.Threaded = .init(std.heap.page_allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var waited_ms: u32 = 0;
    while (waited_ms < 30_000) : (waited_ms += 200) {
        if (std.c.getppid() == 1) break;
        std.Io.sleep(io, .fromMilliseconds(200), .awake) catch {};
    }
    if (waited_ms >= 30_000) {
        log.print("[updater] restart helper: timeout waiting for old instance", .{});
        return;
    }
    const alloc = std.heap.page_allocator;
    var attempt: u32 = 0;
    while (attempt < 5) : (attempt += 1) {
        log.print("[updater] restart helper: spawn {s} (attempt {d})", .{ target, attempt + 1 });
        const child = std.process.spawn(io, .{ .argv = &.{target} }) catch |e| {
            log.print("[updater] restart helper: spawn failed: {s}", .{@errorName(e)});
            return;
        };
        const id = child.id orelse return;
        const pid: std.c.pid_t = @intCast(id);
        var observe_ms: u32 = 0;
        var exited = false;
        var code: u32 = 0;
        while (observe_ms < 3000) : (observe_ms += 100) {
            var status: c_int = 0;
            const r = std.c.waitpid(pid, &status, std.c.W.NOHANG);
            if (r == pid) {
                exited = true;
                code = if ((status & 0x7f) == 0) @intCast((status >> 8) & 0xff) else 1;
                break;
            }
            std.Io.sleep(io, .fromMilliseconds(100), .awake) catch {};
        }
        if (!exited) {
            log.print("[updater] target healthy after 3s", .{});
            return;
        }
        if (code == 5) {
            std.Io.sleep(io, .fromMilliseconds(400), .awake) catch {};
            continue;
        }
        if (code != 0) {
            if (rollbackStagedMacos(alloc, target)) {
                log.print("[updater] target exited with {d}, rolled back to backup", .{code});
                const old_child = std.process.spawn(io, .{ .argv = &.{target} }) catch return;
                _ = old_child;
            } else {
                log.print("[updater] target exited with {d}, no backup available", .{code});
            }
        }
        return;
    }
    log.print("[updater] restart helper: exit-5 retry attempts exhausted", .{});
}

/// 冒烟时长（毫秒）：非数字/0 → 0（正常运行）；上限 10 分钟防 CI 挂死。
fn parseSmokeMs(raw: ?[]const u8) u32 {
    const s = raw orelse return 0;
    const v = std.fmt.parseInt(u32, std.mem.trim(u8, s, " \t\r\n"), 10) catch return 0;
    return @min(v, 600_000);
}

const testing = std.testing;

test "macos: parseSmokeMs 边界" {
    try testing.expectEqual(@as(u32, 0), parseSmokeMs(null));
    try testing.expectEqual(@as(u32, 0), parseSmokeMs("abc"));
    try testing.expectEqual(@as(u32, 5000), parseSmokeMs("5000"));
    try testing.expectEqual(@as(u32, 5000), parseSmokeMs(" 5000\n"));
    try testing.expectEqual(@as(u32, 600_000), parseSmokeMs("999999999"));
}

// ---- v0.4.7 Carbon：全局热键 ----
const EventTypeSpec = extern struct { eventClass: c_uint, eventKind: c_uint };
const EventHotKeyID = extern struct { signature: u32, id: u32 };

// ---- v0.5.8：系统信息（sysctl / IOKit / CoreFoundation）----
extern "c" fn sysctlbyname(name: [*:0]const u8, oldp: ?*anyopaque, oldlenp: ?*usize, newp: ?*anyopaque, newlen: usize) c_int;
extern "c" fn IOServiceMatching(name: [*:0]const u8) ?Id;
extern "c" fn IOServiceGetMatchingServices(port: c_uint, matching: Id, existing: *c_uint) c_int;
extern "c" fn IOIteratorNext(iterator: c_uint) c_uint;
extern "c" fn IOObjectRelease(obj: c_uint) c_int;
extern "c" fn IORegistryEntryCreateCFProperty(entry: c_uint, key: Id, allocator: ?Id, options: c_uint) ?Id;
extern "c" fn CFRelease(cf: Id) void;
extern "c" fn CFStringCreateWithCString(allocator: ?Id, c_str: [*:0]const u8, encoding: c_uint) ?Id;
extern "c" fn CFStringGetCString(cf: Id, buf: [*]u8, buf_len: c_long, encoding: c_uint) bool;
extern "c" fn CFDataGetLength(cf: Id) c_long;
extern "c" fn CFDataGetBytePtr(cf: Id) ?[*]const u8;
extern "c" fn CFGetTypeID(cf: Id) c_ulong;
extern "c" fn CFStringGetTypeID() c_ulong;
extern "c" fn CFDataGetTypeID() c_ulong;

const kCFStringEncodingUTF8: c_uint = 0x08000100;

/// sysctl 字符串值 → 调用方缓冲（去掉结尾 NUL）；失败/空返回 null。
fn sysctlString(name: [*:0]const u8, buf: []u8) ?[]const u8 {
    var len = buf.len;
    if (sysctlbyname(name, buf.ptr, &len, null, 0) != 0 or len == 0) return null;
    return std.mem.sliceTo(buf[0..len], 0);
}

fn ioProperty(entry: c_uint, key: [*:0]const u8) ?Id {
    const k = CFStringCreateWithCString(null, key, kCFStringEncodingUTF8) orelse return null;
    defer CFRelease(k);
    return IORegistryEntryCreateCFProperty(entry, k, null, 0);
}

/// CFString / CFData 属性值拷进调用方缓冲（放不下或类型不符返回 null）。
fn cfToBuf(cf: Id, buf: []u8) ?[]const u8 {
    var tmp: [512]u8 = undefined;
    const value: []const u8 = if (CFGetTypeID(cf) == CFStringGetTypeID()) blk: {
        if (!CFStringGetCString(cf, &tmp, tmp.len, kCFStringEncodingUTF8)) return null;
        break :blk std.mem.sliceTo(&tmp, 0);
    } else if (CFGetTypeID(cf) == CFDataGetTypeID()) blk: {
        break :blk macos_sysinfo.cfDataToString(cfDataBytes(cf) orelse return null) orelse return null;
    } else return null;
    if (value.len > buf.len) return null;
    @memcpy(buf[0..value.len], value);
    return buf[0..value.len];
}

fn cfDataBytes(cf: Id) ?[]const u8 {
    if (CFGetTypeID(cf) != CFDataGetTypeID()) return null;
    const len = CFDataGetLength(cf);
    if (len <= 0) return null;
    const p = CFDataGetBytePtr(cf) orelse return null;
    return p[0..@intCast(len)];
}

fn cfDataU16Le(cf: Id) ?u16 {
    return macos_sysinfo.cfDataToU16Le(cfDataBytes(cf) orelse return null);
}

// open 是可变参数函数：Apple arm64 的可变参数必须走栈，按固定参数声明会把 mode
// 传成垃圾值（x86_64 走寄存器恰好传对），建出来的锁文件权限随机 → 后续 open 失败。
extern "c" fn open(path: [*:0]const u8, flags: c_int, ...) c_int;
extern "c" fn flock(fd: c_int, op: c_int) c_int;
extern "c" fn close(fd: c_int) c_int;
extern "c" fn fcntl(fd: c_int, cmd: c_int, ...) c_int;
extern "c" fn GetApplicationEventTarget() ?*anyopaque;
extern "c" fn InstallEventHandler(
    target: ?*anyopaque,
    handler: *const fn (?*anyopaque, ?*anyopaque, ?*anyopaque) callconv(.c) i32,
    num: c_ulong,
    list: *const EventTypeSpec,
    user: ?*anyopaque,
    out: ?*?*anyopaque,
) i32;
extern "c" fn RegisterEventHotKey(code: u32, mods: u32, hk: EventHotKeyID, target: ?*anyopaque, opts: u32, out: *?*anyopaque) i32;
extern "c" fn GetEventParameter(ev: ?*anyopaque, name: u32, desired: u32, actual: ?*u32, size: c_ulong, out_size: ?*c_ulong, data: ?*anyopaque) i32;

fn keyCode(k: []const u8) ?u32 {
    const letters = [_]u32{ 0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6 };
    const digits = [_]u32{ 29, 18, 19, 20, 21, 23, 22, 26, 28, 25 };
    const funcs = [_]u32{ 122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111 };
    if (k.len == 1) {
        const ch = k[0];
        if (ch >= 'A' and ch <= 'Z') return letters[ch - 'A'];
        if (ch >= 'a' and ch <= 'z') return letters[ch - 'a'];
        if (ch >= '0' and ch <= '9') return digits[ch - '0'];
        return null;
    }
    if (k.len >= 2 and k[0] == 'F') {
        const n = std.fmt.parseInt(usize, k[1..], 10) catch return null;
        if (n >= 1 and n <= 12) return funcs[n - 1];
    }
    return null;
}
