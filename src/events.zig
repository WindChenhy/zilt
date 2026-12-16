//! 示例事件处理器（JS→Zig 事件）：每个 pub fn 对应一个事件名。
//! 函数签名约定：fn(ctx: zilt.Context, payload: struct{...}) void（或 !void）。

const std = @import("std");
const zilt = @import("zilt");
const Context = zilt.Context;

/// v0.1.20：Zig 侧订阅内置窗口事件的计数（冒烟断言用）。
/// 说明：内置事件（windowMoved/windowResized/...）现在同时分发到 events 命名空间，
/// 因此这里可以像前端 `window.zilt.on` 一样在 Zig 里收到。
pub var builtin_hits = std.atomic.Value(u32).init(0);

pub fn windowMoved(_: Context, payload: struct { id: u32, x: i32, y: i32 }) void {
    _ = payload;
    _ = builtin_hits.fetchAdd(1, .monotonic);
}

/// 前端日志
pub fn frontendLog(_: Context, payload: struct { msg: []const u8 }) void {
    zilt.log.print("[frontend] {s}", .{payload.msg});
}

/// v0.4.2 H17：页面拖拽桥（window.create({dragSource:true}) 的 runtime 注入
/// dragstart → 事件 dragStartUp {files}）——应用声明此处理器完成 OS 拖出
///（ctx.startDrag；uri-list 类拖拽才桥接，文本选择不受影响）。
pub fn dragStartUp(ctx: Context, payload: struct { files: []const []const u8 }) void {
    if (payload.files.len == 0) return;
    ctx.startDrag(payload.files) catch |err| {
        zilt.log.print("[drag] dragStartUp start failed: {s}", .{@errorName(err)});
    };
}

/// v0.3.16 G25：二进制通道上行帧回显（冒烟 c-bchan）。JS `ch.send(bytes)` →
/// 事件 channelUp（帧 {id, seq, data_b64, sum}）→ 验和 → channelSendBinary
/// 回显 → JS binary 模式解回 Uint8Array + 验收。
/// v0.4.1 H4：处理完每帧后 channelCredit(1) 补充背压窗口（maxInFlight 通道
/// 靠它流动；未启用窗口的通道忽略 credit 事件——两模式共存）。
pub fn channelUp(ctx: Context, payload: struct { id: u32, seq: u32 = 0, data_b64: []const u8, sum: u32 = 0 }) void {
    const bytes = zilt.ipc.channelDecodeBase64(ctx.msg_allocator, payload.data_b64) orelse {
        zilt.log.print("[channel] up frame decode failed", .{});
        return;
    };
    defer ctx.msg_allocator.free(bytes);
    if (zilt.ipc.channelChecksum(bytes) != payload.sum) {
        zilt.log.print("[channel] up frame checksum mismatch", .{});
        return;
    }
    ctx.channelSendBinary(payload.id, payload.seq, bytes);
    ctx.channelCredit(payload.id, 1);
}

// ---- 菜单 / 全局快捷键（v0.1.2）----

pub fn menu(_: Context, payload: struct { id: []const u8 }) void {
    zilt.log.print("[frontend] menu clicked: {s}", .{payload.id});
}

pub fn hotkey(_: Context, payload: struct { id: []const u8 }) void {
    zilt.log.print("[frontend] hotkey fired: {s}", .{payload.id});
}

// ---- 更新器事件（命令/自动流回传） ----

pub fn updateInfo(_: Context, payload: struct { version: []const u8, notes: []const u8 = "" }) void {
    if (payload.version.len == 0) {
        zilt.log.print("[updater] up to date (frontend notice: {s})", .{payload.notes});
    } else {
        zilt.log.print("[updater] frontend notice: update {s} — {s}", .{ payload.version, payload.notes });
    }
}

pub fn updateStaged(_: Context, payload: struct { version: []const u8 }) void {
    zilt.log.print("[updater] staged event: {s} (restart to apply)", .{payload.version});
}

/// v0.2.1：Linux 多窗口冒烟——第二个窗口的探针结果转发回主窗口（id 1）。
/// 事件由冒烟脚本在第二窗口内 emit（验证新窗口的 runtime/invoke/ctx.window_id
/// 路由），这里用 ctx.emitTo(1, ...) 验证 emitTo 的窗口路由链路。
pub fn secondWindowProbe(ctx: Context, payload: struct { ok: bool = false, win_id: u32 = 0, err: []const u8 = "" }) void {
    zilt.log.print("[smoke] secondWindowProbe ok={} win_id={d} err={s}", .{ payload.ok, payload.win_id, payload.err });
    ctx.emitTo(1, "secondWindowProbe", payload);
}

/// v0.6.2：WML 冒烟——`data-zilt-event` 发出的载荷原样回送窗口 1。
/// 只用于验证「点击 → emit」链路（Linux smoke.js 的 wml.bind），不是业务事件。
pub fn wmlProbe(ctx: Context, payload: struct {
    id: ?[]const u8 = null,
    value: ?[]const u8 = null,
    checked: bool = false,
}) void {
    ctx.emitTo(1, "wmlProbe", payload);
}

pub fn updaterFailed(_: Context, payload: struct { stage: []const u8, err: []const u8 }) void {
    zilt.log.print("[updater] failed at '{s}': {s}", .{ payload.stage, payload.err });
}

/// 冒烟测试结果回传：默认仅记录；设置 ZILT_SMOKE_EXIT=1 时按结果退出
///（热重载验证需要应用存活，故退出行为由环境变量控制）。
pub fn smokeResult(ctx: Context, payload: struct {
    greet: bool = false,
    add: bool = false,
    fail: bool = false,
    user: bool = false,
    event: bool = false,
    mode: bool = false,
    clip: bool = false,
    win: bool = false,
    range: bool = false,
    winevent: bool = false,
    // v0.1.8–v0.1.12 新增检查
    windowapi: bool = false,
    eval: bool = false,
    webview: bool = false,
    capability: bool = false,
    clipmulti: bool = false,
    notification: bool = false,
    acl: bool = false,
    spa: bool = false,
    // v0.1.13–v0.1.14 新增检查
    traycheck: bool = false,
    taskbar: bool = false,
    hotkey: bool = false,
    sysinfo: bool = false,
    appearance: bool = false,
    autostart: bool = false,
    storage: bool = false,
    peripheral: bool = false,
    services: bool = false,
    http: bool = false,
    ws: bool = false,
    webviews: bool = false,
    proc: bool = false,
    partition: bool = false,
    wincontrol: bool = false,
    fsops: bool = false,
    channel: bool = false,
    initupd: bool = false,
    http2: bool = false,
    wss: bool = false,
    zigev: bool = false,
    acl2: bool = false,
    fs2: bool = false,
    // v0.1.23
    cdp: bool = false,
    shot: bool = false,
    hdrs: bool = false,
    find: bool = false,
    proxy: bool = false,
    overlay: bool = false,
    // v0.1.24
    proto: bool = false,
    ua: bool = false,
    // v0.3.2：真 scheme / 无痕窗口 / 显示器细化
    scheme: bool = false,
    privacy: bool = false,
    monitor: bool = false,
    // v0.3.3：窗口体验包 II
    exp2: bool = false,
    // v0.3.4：侧车资源
    res: bool = false,
    // v0.3.5：DPAPI 加密 store
    dpapi: bool = false,
    // v0.3.6：SharedBuffer 二进制 IPC
    binipc: bool = false,
    // v0.3.8：协议 POST body（B8）+ 上传进度（E6）
    postbody: bool = false,
    upload: bool = false,
    // v0.3.10：isolation 密封 IPC（C2）
    iso: bool = false,
    // v0.3.11：external_bin sidecar（E1b）
    sidecar: bool = false,
    // v0.3.12：组合模式（A11）
    comp: bool = false,
    // v0.3.14：窗口 API 收尾（c-win3）+ app.quit 收尾标记
    win3: bool = false,
    // v0.3.15：printToPdf（c-pdf）+ Settings3/6 开关面（c-acc）
    pdf: bool = false,
    acc: bool = false,
    // v0.3.16：屏幕/任务栏/托盘细化（c-sys2）+ 二进制通道（c-bchan）
    sys2: bool = false,
    bchan: bool = false,
    // v0.4.0：H7/H8/H9 窗口开关与物理面（c-v04）+ H11 GPU（c-gpu）+ H10 数值徽标（c-bcount）
    v04: bool = false,
    gpu: bool = false,
    bcount: bool = false,
    // v0.4.1：H4 channel 背压（c-bp）+ H14 断点续传（c-tus）
    bp: bool = false,
    tus: bool = false,
    // v0.4.2：H16 reparent（c-v042）+ H15 计划通知（c-sched）+ H3 加密 store（c-secret）
    v042: bool = false,
    sched: bool = false,
    secret: bool = false,
    // v0.6.4：IPC 基准探针（c-bench——invoke 延迟 + 二进制 channel 回环 mini 规格）
    bench: bool = false,
    // v0.7.0：进程外插件回环（c-plugin——echo/fail/未声明三断言）
    plugin: bool = false,
    // v0.11.4：on_new_window hook（c-wnhook）+ per-webview UA/快捷键（c-wvua）
    // + reparent/事件路由（c-wvreparent）+ 子 webview CDP 隔离（c-wvcdp）
    wnhook: bool = false,
    wvua: bool = false,
    wvreparent: bool = false,
    wvcdp: bool = false,
    // v0.11.5：DevTools 元素检查器（c-inspect）
    inspect: bool = false,
    appquit: bool = false,
    fatal: ?[]const u8 = null,
}) void {
    var ok = false;
    var appquit = false;
    if (payload.fatal) |f| {
        zilt.log.print("[smoke] FATAL(frontend): {s}", .{f});
    } else {
        ok = payload.greet and payload.add and payload.fail and payload.user and payload.event and payload.mode and payload.clip and payload.win and payload.range and payload.winevent and
            payload.windowapi and payload.eval and payload.webview and payload.capability and payload.clipmulti and payload.notification and payload.acl and payload.spa and
            payload.traycheck and payload.taskbar and payload.hotkey and payload.sysinfo and payload.appearance and payload.autostart and payload.storage and payload.peripheral and payload.services and payload.http and payload.ws and payload.webviews and payload.proc and payload.partition and payload.wincontrol and payload.fsops and payload.channel and payload.initupd and payload.http2 and payload.wss and payload.zigev and payload.acl2 and payload.fs2 and
            payload.cdp and payload.shot and payload.hdrs and payload.find and payload.proxy and payload.overlay and payload.proto and payload.ua and
            payload.scheme and payload.privacy and payload.monitor and payload.exp2 and payload.res and payload.dpapi and payload.binipc and
            payload.postbody and payload.upload and payload.iso and payload.sidecar and payload.comp and payload.win3 and payload.pdf and payload.acc and payload.sys2 and payload.bchan and
            payload.v04 and payload.gpu and payload.bcount and payload.bp and payload.tus and payload.v042 and payload.sched and payload.secret and payload.bench and payload.plugin and
            payload.wnhook and payload.wvua and payload.wvreparent and payload.wvcdp and payload.inspect;
        appquit = payload.appquit;
        if (ok) {
            zilt.log.print("[smoke] ALL CHECKS PASSED (81 checks: core-10 + window-api/eval/webview-api/capability/clipboard-multi/notification/acl/spa + tray-check/taskbar/hotkey/sysinfo/appearance/autostart + store/fs + path/log/state + services + http + ws + webviews + proc + partition + wincontrol + fsops + channel + initupd + http2 + wss + zigev + acl2 + fs2 + cdp + shot + inspect + hdrs + find + proxy + overlay + proto + ua + scheme/privacy/monitor/exp2/res/dpapi/binipc/postbody/upload/iso/sidecar/comp/win3/pdf/acc/sys2/bchan/v04/gpu/bcount/bp/tus/v042/sched/secret/bench/plugin + wnhook/wvua/wvreparent/wvcdp + appquit)", .{});
        } else {
            zilt.log.print("[smoke] FAILED greet={} add={} fail={} user={} event={} mode={} clip={} win={} range={} winevent={} windowapi={} eval={} webview={} capability={} clipmulti={} notification={}", .{
                payload.greet, payload.add, payload.fail, payload.user, payload.event, payload.mode, payload.clip,
                payload.win, payload.range, payload.winevent, payload.windowapi, payload.eval, payload.webview,
                payload.capability, payload.clipmulti, payload.notification,
            });
            zilt.log.print("[smoke] FAILED(2) acl={} spa={} traycheck={} taskbar={} hotkey={} sysinfo={} appearance={} autostart={} storage={} peripheral={} services={} http={} ws={} webviews={} proc={} partition={} wincontrol={} fsops={} channel={} initupd={} http2={} wss={} zigev={} acl2={} fs2={}", .{
                payload.acl, payload.spa, payload.traycheck, payload.taskbar, payload.hotkey, payload.sysinfo,
                payload.appearance, payload.autostart, payload.storage, payload.peripheral, payload.services,
                payload.http, payload.ws, payload.webviews, payload.proc, payload.partition, payload.wincontrol, payload.fsops, payload.channel, payload.initupd, payload.http2, payload.wss, payload.zigev, payload.acl2, payload.fs2,
            });
            zilt.log.print("[smoke] FAILED(3) cdp={} shot={} hdrs={} find={} proxy={} overlay={} proto={} ua={} scheme={} privacy={} monitor={} exp2={} res={} dpapi={} binipc={} postbody={} upload={} iso={} sidecar={} comp={} win3={} pdf={} acc={} sys2={} bchan={} v04={} gpu={} bcount={} bp={} tus={}", .{
                payload.cdp, payload.shot, payload.hdrs, payload.find, payload.proxy, payload.overlay, payload.proto, payload.ua,
                payload.scheme, payload.privacy, payload.monitor, payload.exp2, payload.res, payload.dpapi, payload.binipc, payload.postbody, payload.upload, payload.iso, payload.sidecar, payload.comp, payload.win3, payload.pdf, payload.acc, payload.sys2, payload.bchan,
                payload.v04, payload.gpu, payload.bcount, payload.bp, payload.tus,
            });
            zilt.log.print("[smoke] FAILED(4) v042={} sched={} secret={} bench={} plugin={}", .{ payload.v042, payload.sched, payload.secret, payload.bench, payload.plugin });
            zilt.log.print("[smoke] FAILED(5) wnhook={} wvua={} wvreparent={} wvcdp={} inspect={}", .{ payload.wnhook, payload.wvua, payload.wvreparent, payload.wvcdp, payload.inspect });
        }
    }

    // ZILT_SMOKE_EXIT 是 Windows 自动化（CI/本地冒烟）用的一次性开关；
    // 环境变量读取目前仍是 Win32 实现（Linux 侧 v0.2.2 随系统集成一起补）。
    // v0.3.14：appquit=true 且全部通过时不在此退出——前端在事件之后调
    // window.zilt.app.quit(0) 收尾（app.quit 的正常退出路径由此获得 E2E 覆盖；
    // quit 失败 → 冒烟安全网计时器 exit 124 → 失败）。失败路径仍照常退出。
    if (@import("builtin").os.tag == .windows) {
        const alloc = std.heap.page_allocator;
        if (zilt.platform_windows.win32.getEnvUtf8(alloc, "ZILT_SMOKE_EXIT")) |v| {
            defer alloc.free(v);
            if (v.len > 0 and v[0] == '1' and !(ok and appquit)) ctx.quit(if (ok) 0 else 1);
        }
    }
}
