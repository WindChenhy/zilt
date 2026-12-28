//! v0.9.0：iOS 后端（UIKit + WKWebView，单窗口首版）。
//!
//! 与 macOS 共用传输约定（`docs/ZILT.md` §6.3）：
//!   - 上行：`window.webkit.messageHandlers.zilt.postMessage({...})`
//!   - 下行：`window.__ziltDeliver({...})`（`ipc.runtime_js` 原样注入，不改 runtime）
//!   - 资产：`zilt://app/*`（WKURLSchemeHandler，无本地端口）
//!
//! 首版边界（能力矩阵见 `interface.zig::ios_capabilities`）：只支持首窗口；
//! 多窗口/托盘/菜单/全局快捷键/任务栏 → NotSupported / no-op；插件、headless/MCP/
//! server、更新器不在 iOS 上启用。WebKit 回调都在主线程到达，不需要跨线程队列。
//!
//! 入口：Xcode 侧 `main.swift` 调用本库导出的 `zilt_ios_start()`（见
//! `src/mobile_ios_main.zig`，那里持有应用 `Config`）。

const std = @import("std");
const builtin = @import("builtin");

const log = @import("../../log.zig");
const ipc = @import("../../ipc.zig");
const asset_routes = @import("../../asset_routes.zig");
const inflate = @import("../../inflate.zig");
const builtin_cmds = @import("../../builtin.zig");
const bindings = @import("../../bindings.zig");
const clipboard = @import("../../clipboard.zig");
const system_api = @import("../../system_api.zig");
const notification = @import("../../notification.zig");
const mobile_store = @import("../../mobile_store.zig");
const store_mod = @import("../../store.zig");
const security = @import("../../security.zig");
const acl_store = @import("../../acl_store.zig");
const fs_shared = @import("../../fs_shared.zig");
const mobile_plugins = @import("../../mobile_plugins.zig");
const http_shared = @import("../../http_shared.zig");
const Config = @import("../../config.zig").Config;
const objc = @import("../macos/objc.zig");
const keychain = @import("keychain.zig");
const native_plugins = @import("native_plugins.zig");
const window_table = @import("../../window_table.zig");
const sqlite = @import("../../sqlite_ffi.zig");
const ws_bridge = @import("ws_bridge.zig");
const mobile_dialog = @import("../../mobile_dialog.zig");
const mobile_native = @import("../../mobile_native.zig");
const profile = @import("../../webview_profile.zig");
const webview = @import("../../webview.zig");

pub const platform_name = "ios";

const scheme = "zilt";
const scheme_host = "app";
const entry_path = "/index.html";

extern "c" fn UIApplicationMain(argc: c_int, argv: [*]?[*:0]u8, principal: ?Id, delegate: ?Id) c_int;
extern "c" fn dispatch_queue_create(label: [*:0]const u8, attr: ?*anyopaque) ?*anyopaque;
extern "c" fn class_copyMethodList(cls: ?*anyopaque, out_count: *c_uint) ?[*]?*anyopaque;
extern "c" fn method_getName(m: ?*anyopaque) ?*anyopaque;
extern "c" fn sel_getName(s: ?*anyopaque) [*:0]const u8;

/// v0.9.1 冒烟探针：页面加载完成后注入，验证「runtime 注入 + JS→Zig→JS 往返」。
/// 与 macOS 的 `__zilt.macosProbe` 同构（只是 event 名和 greet 参数换成 ios）。
/// v0.10.10：`window.create` 开的附加窗口只跑这段——
/// 统计 600ms 内收到的事件数（应为 0，说明窗口 1 的事件没漏过来），并把自身 URL 报回去。
const extra_probe_js =
    \\(async () => {
    \\  let leaked = 0;
    \\  const off = window.zilt.on("nativePluginResult", function () { leaked++; });
    \\  await new Promise(function (r) { setTimeout(r, 600); });
    \\  try { off(); } catch (e) {}
    \\  let list = null;
    \\  try { list = await window.zilt.window.list(); } catch (e) { list = "ERR:" + String(e); }
    \\  window.webkit.messageHandlers.zilt.postMessage({zilt:1,kind:"event",
    \\    name:"__zilt.win2Marker", payload:{href: location.href, leaked: leaked, list: list}});
    \\})();
;

const probe_js =
    \\(async () => {
    \\  let greet = null, err = null, clip = null, info = null, storeOk = false;
    \\  try { greet = await window.zilt.invoke("greet", { name: "ios" }); }
    \\  catch (e) { err = String(e); }
    \\  try {
    \\    await window.zilt.invoke("__zilt.clipboard", { action: "write", format: "text", text: "zilt-ios" });
    \\    const r = await window.zilt.invoke("__zilt.clipboard", { action: "read", format: "text" });
    \\    clip = r === null ? "null" : (typeof r === "string" ? r : (r && (r.text || r.value)) || "empty");
    \\  } catch (e) { clip = "ERR:" + String(e); }
    \\  let clipHtmlOk = false;
    \\  try {
    \\    await window.zilt.invoke("__zilt.clipboard", { action: "write", format: "html", html: "<b>zilt-ios</b>" });
    \\    const rh = await window.zilt.invoke("__zilt.clipboard", { action: "read", format: "html" });
    \\    const vh = typeof rh === "string" ? rh : ((rh && (rh.html || rh.value)) || "");
    \\    clipHtmlOk = String(vh).indexOf("<b>zilt-ios</b>") >= 0;
    \\  } catch (e) { clipHtmlOk = false; }
    \\  try {
    \\    await window.zilt.store.set("zilt-smoke", "ios-store");
    \\    storeOk = (await window.zilt.store.get("zilt-smoke")) === "ios-store";
    \\    await window.zilt.store.remove("zilt-smoke");
    \\  } catch (e) { storeOk = false; }
    \\  try { info = await window.zilt.invoke("__zilt.system", { action: "info", kind: "os" }); }
    \\  catch (e) { info = null; }
    \\  let share = null, haptic = null, notif = null;
    \\  try { haptic = await window.zilt.invoke("__zilt.mobile", { action: "haptic", kind: "medium" }); }
    \\  catch (e) { haptic = "ERR:" + String(e); }
    \\  try { notif = await window.zilt.invoke("__zilt.notification", { action: "show", title: "Zilt iOS", body: "hello" }); }
    \\  catch (e) { notif = "ERR:" + String(e); }
    \\  let geoWired = false;
    \\  try { await window.zilt.invoke("__zilt.mobile", { action: "location" }); }
    \\  catch (e) { geoWired = String(e).indexOf("MissingRequestId") >= 0; }
    \\  let bioWired = false, bioAvail = null;
    \\  try { await window.zilt.invoke("__zilt.mobile", { action: "biometric" }); }
    \\  catch (e) { bioWired = String(e).indexOf("MissingRequestId") >= 0; }
    \\  try { bioAvail = await window.zilt.mobile.biometric.available(); } catch (e) { bioAvail = null; }
    \\  const bioStatusFields = !!(bioAvail && typeof bioAvail.deviceCredential === "boolean");
    \\  // v0.11.0：条码扫描 API。**不**在 CI 里真开相机——模拟器有虚拟相机，扫描页会
    \\  // 一直等用户取消，探针会永久挂住（首轮实测）。真机手测见 docs/ZILT.md §2.8。
    \\  const barcodeApiOk = !!(window.zilt.mobile && window.zilt.mobile.barcode
    \\    && typeof window.zilt.mobile.barcode.scan === "function");
    \\  // v0.11.0：NFC NDEF API。同样不在 CI 里真开（模拟器若 readingAvailable=true
    \\  // 会弹出系统 NFC 界面并等到超时，探针会挂住）。真机手测见 §2.8。
    \\  const nfcApiOk = !!(window.zilt.mobile && window.zilt.mobile.nfc
    \\    && typeof window.zilt.mobile.nfc.read === "function");
    \\  // v0.11.1：远程推送 API（不在 CI 里真调 register，避免系统权限弹窗挂住探针）
    \\  const pushApiOk = !!(window.zilt.mobile && window.zilt.mobile.push
    \\    && typeof window.zilt.mobile.push.register === "function");
    \\  const pickerApiOk = typeof window.zilt.mobile.save === "function"
    \\    && typeof window.zilt.mobile.pickFolder === "function";
    \\  let nativeOk = false, nativeList = null, nativeErr = null;
    \\  try {
    \\    nativeList = await window.zilt.nativePlugins.list();
    \\    const r = await window.zilt.nativePlugins.invoke("demoNative", "echo", { n: 7 });
    \\    nativeOk = nativeList.length > 0 && r && r.n === 7;
    \\    if (!nativeOk) nativeErr = r && (r.error || JSON.stringify(r));
    \\  } catch (e) { nativeOk = false; nativeErr = String(e); }
    \\  // v0.12.3：原生插件窗口上下文（新 ABI：windowId / UIViewController / 主线程）
    \\  // 与旧 ABI 兼容 shim（legacyNative 仍走旧注册签名）
    \\  let nativeCtxOk = false, legacyOk = false, nativeCtx = null;
    \\  try {
    \\    const rc = await window.zilt.nativePlugins.invoke("demoNative", "echo", { n: 7 });
    \\    nativeCtx = rc && rc.ctx || null;
    \\    nativeCtxOk = !!(nativeCtx && nativeCtx.windowId === 1
    \\      && nativeCtx.hasViewController === true && nativeCtx.mainThread === true);
    \\    const lg = await window.zilt.nativePlugins.invoke("legacyNative", "echo", { legacy: 1 });
    \\    legacyOk = !!(lg && lg.legacy === 1);
    \\  } catch (e) { nativeCtxOk = false; legacyOk = false; }
    \\  let winListOk = false, winList = null;
    \\  try {
    \\    winList = await window.zilt.window.list();
    \\    winListOk = Array.isArray(winList) && winList.length > 0 && winList[0].id === 1 && winList[0].width > 0;
    \\  } catch (e) { winListOk = false; }
    \\  // v0.10.10：窗口能力按设备分流——
    \\  //  iPhone：create 如实返回 null（系统只允许一个 scene），且不得留下幽灵窗口行
    \\  //  iPad：create 真开第二窗口，list 里多一行、state(新 id) 返回自己
    \\  //  两种模式都要：一次 invoke 只投递一次事件（无重复/广播）
    \\  let winSingleOk = false, winGhostOk = false, winCreateBlocked = false, evtOnceOk = false;
    \\  let win2Ok = false, state2Ok = false, afterList = null;
    \\  let winSingleBlocked = false, winLimitOk = false, winReuseOk = false;
    \\  let winFullCount = 0, winLimitErr = "", reusedId = null;
    \\  let createdId = null, winMode = "single";
    \\  try {
    \\    winSingleOk = Array.isArray(winList) && winList.length === 1 && winList[0].id === 1;
    \\    try { await window.zilt.window.state(2); winGhostOk = false; }
    \\    catch (e) { winGhostOk = String(e).indexOf("WindowNotAvailable") >= 0; }
    \\    let singleRespNull = false;
    \\    try {
    \\      const r = await window.zilt.window.create({ url: "second.html?win2=1", title: "Second" });
    \\      createdId = (r && r.id) || null;
    \\      singleRespNull = !!r && r.id === null;
    \\    } catch (e) { createdId = null; }
    \\    winCreateBlocked = createdId === null;
    \\    winSingleBlocked = winCreateBlocked && singleRespNull;
    \\    winMode = createdId === null ? "single" : "multi";
    \\    if (createdId !== null) {
    \\      await new Promise(function (r) { setTimeout(r, 1500); });
    \\      afterList = await window.zilt.window.list();
    \\      // 不要求"恰好 2 个"：应用自己也可能再开窗（demo 页就会），
    \\      // 只断言 create 返回的 id 真在列表里、且窗口数 >= 2。
    \\      win2Ok = Array.isArray(afterList) && afterList.length >= 2
    \\        && afterList.some(function (w) { return w.id === createdId; });
    \\      try {
    \\        const st = await window.zilt.window.state(createdId);
    \\        state2Ok = !!st && st.id === createdId;
    \\      } catch (e) { state2Ok = false; }
    \\    } else {
    \\      afterList = await window.zilt.window.list();
    \\      winSingleOk = winSingleOk && Array.isArray(afterList) && afterList.length === 1;
    \\    }
    \\    let evtCount = 0;
    \\    const offEvt = window.zilt.on("nativePluginResult", function () { evtCount++; });
    \\    try {
    \\      await window.zilt.nativePlugins.invoke("demoNative", "echo", { once: 1 });
    \\      await new Promise(function (r) { setTimeout(r, 400); });
    \\      evtOnceOk = evtCount === 1;
    \\    } finally { try { offEvt(); } catch (e) {} }
    \\    // v0.10.12：iPad 真表满路径——填满 8 个窗口后第 9 次 create 必须显式
    \\    // WindowLimitReached；关闭一个后重建必须复用刚释放的 id（最小空闲）。
    \\    if (winMode === "multi") {
    \\      const extra = [];
    \\      for (let i = 0; i < 16; i++) {
    \\        try {
    \\          const rr = await window.zilt.window.create({ url: "second.html?fill=" + i, title: "Fill" });
    \\          if (rr && rr.id) extra.push(rr.id); else break;
    \\        } catch (e) { winLimitErr = String(e); break; }
    \\      }
    \\      const fullList = await window.zilt.window.list();
    \\      winFullCount = Array.isArray(fullList) ? fullList.length : 0;
    \\      // 关掉已确认连接并加载完成的第二窗口（id 由 create 返回），等槽位释放后重建
    \\      const closeId = createdId;
    \\      let closed = false, recreateId = null;
    \\      if (closeId !== null) {
    \\        try { closed = await window.zilt.window.close(closeId); } catch (e) {}
    \\        for (let t = 0; t < 60; t++) {
    \\          await new Promise(function (r) { setTimeout(r, 100); });
    \\          try {
    \\            const l = await window.zilt.window.list();
    \\            if (!l.some(function (w) { return w.id === closeId; })) break;
    \\          } catch (e) {}
    \\        }
    \\        try {
    \\          const rr2 = await window.zilt.window.create({ url: "second.html?reuse=1", title: "Reuse" });
    \\          recreateId = (rr2 && rr2.id) || null;
    \\        } catch (e) { winLimitErr += "|reuse:" + String(e); }
    \\      }
    \\      reusedId = recreateId;
    \\      winLimitOk = winLimitErr.indexOf("WindowLimitReached") >= 0 && winFullCount === 8;
    \\      winReuseOk = closed && recreateId === closeId;
    \\    }
    \\  } catch (e) { winSingleOk = false; }
    \\  // v0.12.0：移动端 SQL（系统 SQLite）——建表 / 带参数插入 / 查询 / 迁移事务
    \\  let sqlOk = false, sqlErr = null;
    \\  try {
    \\    const roots = await window.zilt.fs.roots();
    \\    const sdb = String(roots.appData || "") + "/zilt-sql-smoke.db";
    \\    if (!roots.appData) throw new Error("no appData root");
    \\    await window.zilt.sql.execute(sdb, "DROP TABLE IF EXISTS zilt_smoke");
    \\    await window.zilt.sql.execute(sdb, "CREATE TABLE zilt_smoke (id INTEGER PRIMARY KEY, name TEXT, score REAL)");
    \\    const ins = await window.zilt.sql.execute(sdb, "INSERT INTO zilt_smoke (name, score) VALUES (?, ?)", ["ios", 1.5]);
    \\    const q = await window.zilt.sql.query(sdb, "SELECT id, name, score FROM zilt_smoke WHERE id = ?", [ins.last_id]);
    \\    await window.zilt.sql.migrate(sdb, 1, ["ALTER TABLE zilt_smoke ADD COLUMN note TEXT"]);
    \\    const ins2 = await window.zilt.sql.execute(sdb, "INSERT INTO zilt_smoke (name, score, note) VALUES (?, ?, ?)", ["n2", 2.5, "ok"]);
    \\    const q2 = await window.zilt.sql.query(sdb, "SELECT note FROM zilt_smoke WHERE id = ?", [ins2.last_id]);
    \\    sqlOk = !!ins && ins.changes === 1 && ins.last_id >= 1 && Array.isArray(q) && q.length === 1
    \\      && q[0].name === "ios" && q[0].score === 1.5
    \\      && Array.isArray(q2) && q2.length === 1 && q2[0].note === "ok";
    \\    await window.zilt.sql.execute(sdb, "DROP TABLE zilt_smoke");
    \\  } catch (e) { sqlErr = String(e); }
    \\  // v0.12.1：移动端 WebSocket（本地 echo 服务：scripts/ws_echo.py :8765；open 事件可能
    \\  // 早于 JS 订阅，故 open 缺失时 600ms 后直接尝试发送，以 echo 为准）
    \\  let wsOk = false, wsErr = null;
    \\  try {
    \\    const wsId = await window.zilt.ws.connect("ws://127.0.0.1:8765/echo");
    \\    const wsEvents = [];
    \\    const wsOff = window.zilt.ws.on(wsId, (p) => wsEvents.push(p));
    \\    let sent = false;
    \\    await new Promise((resolve, reject) => {
    \\      const t0 = Date.now();
    \\      const tick = () => {
    \\        if (!sent && (wsEvents.some((e) => e.kind === "open") || Date.now() - t0 > 600)) {
    \\          sent = true;
    \\          window.zilt.ws.send(wsId, "ws-smoke-ios").catch(() => { sent = false; });
    \\        }
    \\        if (sent && wsEvents.some((e) => e.kind === "message" && e.data === "ws-smoke-ios")) return resolve();
    \\        if (wsEvents.some((e) => e.kind === "error")) return reject(new Error("ws error: " + JSON.stringify(wsEvents)));
    \\        if (Date.now() - t0 > 8000) return reject(new Error("ws timeout: " + JSON.stringify(wsEvents.map((e) => e.kind))));
    \\        setTimeout(tick, 100);
    \\      };
    \\      tick();
    \\    });
    \\    await window.zilt.ws.close(wsId, 1000, "done");
    \\    await new Promise((resolve) => {
    \\      const t0 = Date.now();
    \\      const tick = () => {
    \\        if (wsEvents.some((e) => e.kind === "close") || Date.now() - t0 > 3000) resolve();
    \\        else setTimeout(tick, 100);
    \\      };
    \\      tick();
    \\    });
    \\    wsOff();
    \\    wsOk = wsEvents.some((e) => e.kind === "message" && e.data === "ws-smoke-ios")
    \\      && wsEvents.some((e) => e.kind === "close");
    \\  } catch (e) { wsErr = String(e); }
    \\  // v0.12.2：异步消息对话框（message / confirm / ask；CI 经 ZILT_DIALOG_AUTO 自动响应）
    \\  const dialogApiOk = !!(window.zilt.mobile && window.zilt.mobile.dialog
    \\    && typeof window.zilt.mobile.dialog.message === "function"
    \\    && typeof window.zilt.mobile.dialog.confirm === "function"
    \\    && typeof window.zilt.mobile.dialog.ask === "function");
    \\  let dialogOk = false, dialogErr = null;
    \\  if (window.__ziltDialogAuto) {
    \\    // iOS dismiss 动画释放 presentedViewController 需一次 runloop；连续对话框之间留 450ms 间隔
    \\    const dlgPause = function () { return new Promise(function (r) { setTimeout(r, 450); }); };
    \\    try {
    \\      const m = await window.zilt.mobile.dialog.message("zilt-message", { title: "Zilt Message", okText: "OK" });
    \\      await dlgPause();
    \\      const c1 = await window.zilt.mobile.dialog.confirm("zilt-confirm-ok", { title: "Zilt Confirm", okText: "Yes", cancelText: "No" });
    \\      await dlgPause();
    \\      const c2 = await window.zilt.mobile.dialog.confirm("zilt-confirm-cancel", { title: "Zilt Cancel" });
    \\      await dlgPause();
    \\      const a1 = await window.zilt.mobile.dialog.ask("zilt-ask", { title: "Zilt Ask", required: true, maxLength: 32 });
    \\      await dlgPause();
    \\      const a2 = await window.zilt.mobile.dialog.ask("zilt-ask-default", { title: "Zilt Default", defaultValue: "default", maxLength: 32 });
    \\      await dlgPause();
    \\      const a3 = await window.zilt.mobile.dialog.ask("zilt-ask-cancel", { title: "Zilt Ask Cancel", defaultValue: "keep" });
    \\      await dlgPause();
    \\      const bad = await window.zilt.mobile.dialog.message("", {});
    \\      dialogOk = !!m && m.ok === true && m.action === "message" && m.confirmed === true && m.cancelled === false && m.error === null
    \\        && !!c1 && c1.ok === true && c1.action === "confirm" && c1.confirmed === true && c1.cancelled === false
    \\        && !!c2 && c2.ok === true && c2.action === "confirm" && c2.confirmed === false && c2.cancelled === true
    \\        && !!a1 && a1.ok === true && a1.action === "ask" && a1.confirmed === true && a1.value === "Zilt-Ask"
    \\        && !!a2 && a2.ok === true && a2.action === "ask" && a2.confirmed === true && a2.value === "default"
    \\        && !!a3 && a3.ok === true && a3.action === "ask" && a3.confirmed === false && a3.cancelled === true && a3.value === ""
    \\        && !!bad && bad.ok === false && bad.error === "InvalidDialogArgs";
    \\    } catch (e) { dialogErr = String(e); }
    \\  }
    \\  // v0.12.2 修复：分享面板模态会阻塞后续 UIAlertController（presentedViewController 非空
    \\  // → DialogInProgress），因此放到对话框断言之后再打开安全分享面板。
    \\  try { share = await window.zilt.invoke("__zilt.mobile", { action: "share", text: "zilt share", url: "https://zilt.app", title: "Zilt" }); }
    \\  catch (e) { share = "ERR:" + String(e); }
    \\  window.webkit.messageHandlers.zilt.postMessage({zilt:1,kind:"event",
    \\    name:"__zilt.iosProbe",
    \\    payload:{hasZilt: typeof window.zilt !== "undefined", greet: greet && greet.message || null,
    \\             err: err, title: document.title, href: location.href, clip: clip, storeOk: storeOk,
    \\             osName: info && info.name || null, osVersion: info && info.version || null,
    \\             batteryLevel: info && info.battery && info.battery.level,
    \\             batteryState: info && info.battery && info.battery.state,
    \\             cameraPerm: info && info.permissions && info.permissions.camera,
    \\             micPerm: info && info.permissions && info.permissions.microphone,
    \\             // WebKit 在 scene 尚未 active 时会让 screen.orientation.type 为 null（CI 偶发），
    \\             // 这里按视口宽高兜底，保证字段始终是合法方向而不是 null。
    \\             orientation: (window.screen && screen.orientation && screen.orientation.type)
    \\               || (window.innerWidth > window.innerHeight ? "landscape-primary" : "portrait-primary"),
    \\             dark: !!(window.matchMedia && matchMedia("(prefers-color-scheme: dark)").matches),
    \\             safeTop: (window.__ziltSafeArea || {}).top,
    \\             safeBottom: (window.__ziltSafeArea || {}).bottom,
    \\             shareOk: share && share.ok === true, hapticOk: haptic && haptic.ok === true,
    \\             notifOk: notif !== null && String(notif) !== "null", geoWired: geoWired,
    \\             bioWired: bioWired, bioAvail: bioAvail, nativeOk: nativeOk, nativeList: nativeList, nativeErr: nativeErr,
    \\             nativeCtxOk: nativeCtxOk, legacyOk: legacyOk, nativeCtx: nativeCtx,
    \\             winListOk: winListOk, winList: winList,
    \\             winMode: winMode, createdId: createdId, win2Ok: win2Ok, state2Ok: state2Ok,
    \\             winSingleOk: winSingleOk, winGhostOk: winGhostOk,
    \\             winCreateBlocked: winCreateBlocked, evtOnceOk: evtOnceOk, afterList: afterList,
    \\             winSingleBlocked: winSingleBlocked, winLimitOk: winLimitOk, winReuseOk: winReuseOk,
    \\             winFullCount: winFullCount, winLimitErr: winLimitErr, reusedId: reusedId,
    \\             clipHtmlOk: clipHtmlOk, bioStatusFields: bioStatusFields,
    \\             barcodeApiOk: barcodeApiOk,
    \\             nfcApiOk: nfcApiOk,
    \\             pushApiOk: pushApiOk,
    \\             sqlOk: sqlOk, sqlErr: sqlErr,
    \\             wsOk: wsOk, wsErr: wsErr,
    \\             dialogApiOk: dialogApiOk, dialogOk: dialogOk, dialogErr: dialogErr,
    \\             pickerApiOk: pickerApiOk}});
    \\})();
;
/// 统一日志：`log show --predicate 'processImagePath CONTAINS "ZiltApp"'` 能抓到。
/// `std.debug.print` 的 stderr 在模拟器上不进 unified log（CI 实证：只有 WebKit 的
/// os_log 行），所以关键链路线走 NSLog。
extern "c" fn NSLog(format: Id, ...) void;
extern "c" fn NSHomeDirectory() Id;
extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
extern "c" fn UIImageJPEGRepresentation(image: Id, quality: f32) ?Id;

pub fn run(comptime config: Config) !void {
    const App = Backend(config);
    return App.main();
}

/// v0.10.9：UIDocumentPicker 的三类用途共用一套 delegate。
const PickMode = enum { import, save, folder };

/// v0.12.2：异步消息对话框单飞状态（UIAlertController 的按钮回调/文本框校验读取）。
const PendingDialog = struct {
    request_id: []u8,
    action: mobile_dialog.Action,
    window_id: u32,
    root: Id,
    alert: Id,
    ok_action: ?Id = null,
    required: bool = false,
    trim: bool = false,
    max_length: u32 = 0,
    /// CI 自动响应脚本下标（ZILT_DIALOG_AUTO 逗号分隔队列，按展示顺序取）
    auto_index: usize = 0,
};

/// 诊断用：把某类的方法表打进日志（选择器名不确定时不再靠猜）
fn dumpSceneClsMethods(cls: Id) void {
    var n: c_uint = 0;
    const list = class_copyMethodList(cls, &n) orelse {
        ilog("[ios] scene cls: no methods", .{});
        return;
    };
    var i: c_uint = 0;
    while (i < n) : (i += 1) {
        const m = list[i] orelse continue;
        const sel = method_getName(m) orelse continue;
        ilog("[ios] scene cls m={s}", .{std.mem.span(sel_getName(sel))});
    }
}

fn Backend(comptime config: Config) type {
    return struct {
        const Self = @This();

        var inst: Self = .{};

        alloc: std.mem.Allocator = std.heap.page_allocator,
        window: ?Id = null,
        webview: ?Id = null,
        root_vc: ?Id = null,
        /// v0.9.4：冷启动深链（didFinishLaunching options 里的 URL），页加载后补发事件
        pending_deeplink: ?[]u8 = null,
        navigated: bool = false,
        ipc_ok: bool = false,
        assets: std.StringHashMapUnmanaged([]u8) = .empty,
        // v0.10.3：Keychain 加密 store（与 Android Keystore 同一语义）
        store: ?mobile_store.Session = null,
        // v0.10.3：文档/照片选择（异步 delegate）
        doc_picker_delegate: ?Id = null,
        image_picker_delegate: ?Id = null,
        pending_pick_id: ?[]u8 = null,
        /// v0.10.10：单飞请求发起窗口（回调只回这一个窗口）
        pending_pick_win: u32 = 1,
        /// v0.10.9：picker 模式（import / save / folder）——同一个 delegate 复用
        pending_pick_mode: PickMode = .import,
        /// v0.12.2：异步消息对话框（单飞；主线程 UIAlertController）
        pending_dialog: ?PendingDialog = null,
        dialog_target: ?Id = null,
        dialog_seq: usize = 0,
        /// v0.10.7：定位（CLLocationManager 单次 requestLocation；delegate 回调）
        location_manager: ?Id = null,
        location_delegate: ?Id = null,
        pending_location_id: ?[]u8 = null,
        pending_location_win: u32 = 1,
        /// v0.10.7：生物识别（LAContext；reply 用全局 block，无捕获）
        pending_biometric_id: ?[]u8 = null,
        pending_biometric_win: u32 = 1,
        /// v0.10.7：原生插件结果回传窗口（v0.12.3：按 requestId 路由到发起窗口，支持并发/多窗）
        plugin_windows: mobile_native.RequestWindows = .{},
        plugin_fallback_win: u32 = 1,
        /// v0.10.12：真实窗口注册表（固定 8 槽；表满 create 显式 WindowLimitReached，
        /// 释放后 id 按最小空闲复用——策略见 window_table.zig）
        wins: window_table.Registry = .{},
        /// 探针是否已注入（只对首窗口跑一次）
        probe_started: bool = false,
        /// v0.11.0：扫码（AVCaptureMetadataOutput）状态——单飞，一次只开一个扫码页
        barcode_vc: ?Id = null,
        barcode_session: ?Id = null,
        barcode_request: ?[]u8 = null,
        barcode_win: u32 = 1,
        barcode_value: ?[]u8 = null,
        barcode_format: ?[]u8 = null,
        barcode_queue: ?*anyopaque = null,
        /// v0.11.0：NFC（NDEF 读 / 写）
        nfc_session: ?Id = null,
        nfc_delegate: ?Id = null,
        nfc_request: ?[]u8 = null,
        nfc_win: u32 = 1,
        nfc_write: bool = false,
        nfc_write_json: ?[]u8 = null,
        nfc_stage: u8 = 0,
        nfc_queue: ?*anyopaque = null,
        /// v0.11.1：远程推送（APNs）——注册请求只回发起窗口，权限状态如实记录
        push_request: ?[]u8 = null,
        push_win: u32 = 1,
        push_foreground: []const u8 = "banner",
        push_permission: []const u8 = "unknown",
        push_center_delegate: ?Id = null,
        push_center_ready: bool = false,
        /// 最近活跃窗口（多 scene 激活时作为 requestingScene）
        last_active_win: u32 = 1,
        /// v0.10.8：scene ↔ 窗口映射（下标 = window_id - 1；iPad 可真多窗口）
        /// v0.10.12：容量固定 8，scene 断开时清槽并释放 wins 里的 id 供复用
        scenes: [window_table.max_windows]?SceneRow = @splat(null),
        /// v1.0.1-e：每窗数据分区/无痕（window.create({partition, incognito})）
        /// 在 spawn 时登记，WKWebView 创建时消费（WKWebsiteDataStore）；scene 断开清理。
        win_profiles: [window_table.max_windows]WinProfile = @splat(.{}),
        pick_seq: u32 = 0,
        /// v0.10.4：ACL 运行时授权表（`{storage_root}/acl.json`；与 Linux/Windows 同语义）。
        /// `main()` 里 init（path=null），`initStorage()` 补 path 后 ensureLoaded。
        /// 此前 `.capability_acl` 属空登记——本字段让登记名副其实。
        acl: acl_store.Grants = undefined,
        /// v0.10.5：HTTP（NSURLSession + delegate；回调走 mainQueue）。
        /// session 惰性创建并复用；ctxs 按 task 指针索引（回调都在主线程，无需加锁）。
        http_session: ?Id = null,
        http_delegate: ?Id = null,
        http_ctxs: std.ArrayListUnmanaged(HttpCtx) = .empty,
        next_http_id_seq: i64 = 1,
        /// v0.12.1：WebSocket 连接 id 序列（链接表在 ws_bridge；事件经 wsEmit → wsEvent）
        next_ws_id_seq: i64 = 1,

        fn main() !void {
            inst = .{ .alloc = std.heap.page_allocator };
            inst.acl = acl_store.Grants.init(inst.alloc, aclIo(), null);
            ws_bridge.install(&wsEmit);
            registerClasses();
            initStorage();
            ilog("[ios] starting (app_id={s}, assets={d})", .{ config.app_id, config.assets.len });
            var argv: [2]?[*:0]u8 = .{ @constCast("zilt"), null };
            _ = UIApplicationMain(1, @ptrCast(&argv), null, objc.nsStringZ("ZiltAppDelegate"));
            return error.IosRunLoopExited;
        }

        // ------------------------------------------------------------------
        // 运行时类（ObjC 运行时建类：不引入 ObjC 源文件/xcodeproj）
        // ------------------------------------------------------------------
        fn registerClasses() void {
            _ = objc.defineSubclass("ZiltAppDelegate", "UIResponder", &.{"UIApplicationDelegate"}, &.{
                .{ .name = "application:didFinishLaunchingWithOptions:", .imp = imp(&onDidFinishLaunching), .types = "c@:@@" },
                // v0.9.2：前后台 / 内存警告
                .{ .name = "applicationDidEnterBackground:", .imp = imp(&onEnterBackground), .types = "v@:@" },
                .{ .name = "applicationWillEnterForeground:", .imp = imp(&onEnterForeground), .types = "v@:@" },
                .{ .name = "applicationDidBecomeActive:", .imp = imp(&onBecomeActive), .types = "v@:@" },
                .{ .name = "applicationWillResignActive:", .imp = imp(&onResignActive), .types = "v@:@" },
                .{ .name = "applicationDidReceiveMemoryWarning:", .imp = imp(&onMemoryWarning), .types = "v@:@" },
                // v0.9.4：深链（Info.plist 里 CFBundleURLTypes 注册 zilt）
                .{ .name = "application:openURL:options:", .imp = imp(&onOpenUrl), .types = "c@:@@" },
                // v0.11.1：APNs 远程推送注册回调
                .{ .name = "application:didRegisterForRemoteNotificationsWithDeviceToken:", .imp = imp(&onDidRegisterPush), .types = "v@:@@" },
                .{ .name = "application:didFailToRegisterForRemoteNotificationsWithError:", .imp = imp(&onDidFailPush), .types = "v@:@@" },
            });
            // v0.11.1：推送前台展示策略（UNUserNotificationCenterDelegate）
            _ = objc.defineSubclass("ZiltNotificationCenterDelegate", "NSObject", &.{"UNUserNotificationCenterDelegate"}, &.{
                .{ .name = "userNotificationCenter:willPresentNotification:withCompletionHandler:", .imp = imp(&onPushWillPresent), .types = "v@:@@@?" },
            });
            // v0.10.8：UIScene 生命周期。窗口由此 delegate 建（AppDelegate 不再建窗），
            // Info.plist 的 UISceneDelegateClassName 指向这个运行时注册的类。
            _ = objc.defineSubclass("ZiltSceneDelegate", "UIResponder", &.{"UISceneDelegate"}, &.{
                .{ .name = "scene:willConnectToSession:options:", .imp = imp(&onSceneWillConnect), .types = "v@:@@@" },
                .{ .name = "sceneDidDisconnect:", .imp = imp(&onSceneDisconnect), .types = "v@:@" },
                .{ .name = "sceneDidBecomeActive:", .imp = imp(&onSceneDidBecomeActive), .types = "v@:@" },
                .{ .name = "sceneWillResignActive:", .imp = imp(&onSceneWillResignActive), .types = "v@:@" },
                .{ .name = "sceneDidEnterBackground:", .imp = imp(&onSceneDidEnterBackground), .types = "v@:@" },
                .{ .name = "sceneWillEnterForeground:", .imp = imp(&onSceneWillEnterForeground), .types = "v@:@" },
            });
            _ = objc.defineSubclass("ZiltViewController", "UIViewController", &.{}, &.{
                .{ .name = "viewDidLoad", .imp = imp(&onViewDidLoad), .types = "v@:" },
                // v0.9.2：安全区 / 旋转 / 明暗
                .{ .name = "viewSafeAreaInsetsDidChange", .imp = imp(&onSafeAreaChanged), .types = "v@:" },
                .{ .name = "viewWillTransitionToSize:withTransitionCoordinator:", .imp = imp(&onTransition), .types = "v@:{CGSize=dd}@@" },
                .{ .name = "traitCollectionDidChange:", .imp = imp(&onTraitChanged), .types = "v@:@@" },
            });
            _ = objc.defineClass("ZiltSchemeHandler", "WKURLSchemeHandler", &.{
                .{ .name = "webView:startURLSchemeTask:", .imp = imp(&onStartTask), .types = "v@:@@" },
                .{ .name = "webView:stopURLSchemeTask:", .imp = imp(&onStopTask), .types = "v@:@@" },
            });
            _ = objc.defineClass("ZiltMessageHandler", "WKScriptMessageHandler", &.{
                .{ .name = "userContentController:didReceiveScriptMessage:", .imp = imp(&onScriptMessage), .types = "v@:@@" },
            });
            _ = objc.defineClass("ZiltNavigationDelegate", "WKNavigationDelegate", &.{
                .{ .name = "webView:didFinishNavigation:", .imp = imp(&onNavigateFinish), .types = "v@:@@" },
            });
            // v0.11.0：NFC NDEF 读 / 写（CoreNFC；无硬件/无 entitlement → 由调用方拿 NfcUnavailable）
            _ = objc.defineSubclass("ZiltNfcDelegate", "NSObject", &.{"NFCNDEFReaderSessionDelegate"}, &.{
                .{ .name = "readerSession:didDetectNDEFs:", .imp = imp(&onNfcDetected), .types = "v@:@@" },
                .{ .name = "readerSession:didInvalidateWithError:", .imp = imp(&onNfcInvalidated), .types = "v@:@@" },
                .{ .name = "readerSession:didDetectTags:", .imp = imp(&onNfcTags), .types = "v@:@@" },
            });
            nfc_block.isa = @ptrCast(&_NSConcreteGlobalBlock);
            push_auth_block.isa = @ptrCast(&_NSConcreteGlobalBlock);
            // v0.11.0：扫码页（AVCaptureSession + AVCaptureMetadataOutput）
            _ = objc.defineSubclass("ZiltBarcodeVC", "UIViewController", &.{"AVCaptureMetadataOutputObjectsDelegate"}, &.{
                .{ .name = "viewDidLoad", .imp = imp(&onBarcodeViewDidLoad), .types = "v@:" },
                .{ .name = "viewDidLayoutSubviews", .imp = imp(&onBarcodeLayout), .types = "v@:" },
                .{ .name = "captureOutput:didOutputMetadataObjects:fromConnection:", .imp = imp(&onBarcodeOutput), .types = "v@:@@@" },
                .{ .name = "cancelTapped", .imp = imp(&onBarcodeCancelTapped), .types = "v@:@" },
                .{ .name = "ziltFinishOnMain", .imp = imp(&onBarcodeFinishOnMain), .types = "v@:" },
            });
            // v0.10.3：文档 / 照片选择（异步 delegate：didPick / cancel）
            _ = objc.defineSubclass("ZiltDocumentPickerDelegate", "NSObject", &.{"UIDocumentPickerDelegate"}, &.{
                .{ .name = "documentPicker:didPickDocumentsAtURLs:", .imp = imp(&onDocumentsPicked), .types = "v@:@@" },
                .{ .name = "documentPickerWasCancelled:", .imp = imp(&onDocumentPickerCancelled), .types = "v@:@" },
            });
            _ = objc.defineSubclass("ZiltImagePickerDelegate", "NSObject", &.{ "UIImagePickerControllerDelegate", "UINavigationControllerDelegate" }, &.{
                .{ .name = "imagePickerController:didFinishPickingMediaWithInfo:", .imp = imp(&onImagePicked), .types = "v@:@@" },
                .{ .name = "imagePickerControllerDidCancel:", .imp = imp(&onImagePickerCancelled), .types = "v@:@" },
            });
            // v0.10.7：定位（CLLocationManagerDelegate；不用 block）
            _ = objc.defineSubclass("ZiltLocationDelegate", "NSObject", &.{"CLLocationManagerDelegate"}, &.{
                .{ .name = "locationManager:didUpdateLocations:", .imp = imp(&onLocationUpdate), .types = "v@:@@" },
                .{ .name = "locationManager:didFailWithError:", .imp = imp(&onLocationFail), .types = "v@:@@" },
                .{ .name = "locationManagerDidChangeAuthorization:", .imp = imp(&onLocationAuth), .types = "v@:@" },
            });
            // v0.10.5：NSURLSession delegate（不用 block：仓库刻意不依赖 block ABI）。
            // delegateQueue 传 mainQueue → 回调都在主线程，状态表无需加锁。
            _ = objc.defineSubclass("ZiltHttpSessionDelegate", "NSObject", &.{"NSURLSessionDataDelegate"}, &.{
                .{ .name = "URLSession:dataTask:didReceiveData:", .imp = imp(&onHttpData), .types = "v@:@@@" },
                .{ .name = "URLSession:task:didCompleteWithError:", .imp = imp(&onHttpComplete), .types = "v@:@@@" },
                .{ .name = "URLSession:task:didSendBodyData:totalBytesSent:totalBytesExpectedToSend:", .imp = imp(&onHttpProgress), .types = "v@:@@qqq" },
            });
            // v0.10.7：LAContext reply 是 block；用 global block（无捕获）
            biometric_block.isa = @ptrCast(&_NSConcreteGlobalBlock);
            // v0.12.2：UIAlertController 文本框校验 / 自动响应 target-action
            _ = objc.defineSubclass("ZiltDialogTextTarget", "NSObject", &.{}, &.{
                .{ .name = "textChanged:", .imp = imp(&onDialogTextChanged), .types = "v@:@" },
                .{ .name = "autoStep:", .imp = imp(&onDialogAutoStep), .types = "v@:@" },
            });
            dialog_ok_block.isa = @ptrCast(&_NSConcreteGlobalBlock);
            dialog_cancel_block.isa = @ptrCast(&_NSConcreteGlobalBlock);
            native_plugins.setEmitter(&pluginEmit);
        }

        fn pluginEmit(message_json: []const u8) void {
            ilog("[ios] nativePluginResult {s}", .{message_json});
            // v0.12.3：按 requestId 路由回发起窗口（旧 ABI 插件同样适用）
            var win: u32 = inst.plugin_fallback_win;
            const rid = jsonField(message_json, "requestId");
            if (rid.len != 0) {
                if (inst.plugin_windows.windowOf(rid)) |w| {
                    win = w;
                    inst.plugin_windows.remove(rid);
                }
            }
            const ev = ipc.encodeEvent(inst.alloc, "nativePluginResult", message_json) catch return;
            defer inst.alloc.free(ev);
            inst.deliverTo(win, ev);
        }

        const NativePluginArgs = struct {
            action: []const u8 = "",
            plugin: []const u8 = "",
            command: []const u8 = "",
            request_id: []const u8 = "",
            payload: []const u8 = "null",
        };

        /// v0.12.3：带调用方窗口上下文派发插件回调。
        /// 上下文 = window_id + 是否主线程（WebKit 回调本就主线程送达，如实标记）+ 调用方 UIViewController。
        fn invokeNativePluginNow(
            alloc: std.mem.Allocator,
            window_id: u32,
            plugin: []const u8,
            command: []const u8,
            payload: []const u8,
            request_id: []const u8,
        ) ![]u8 {
            const vc: ?*anyopaque = if (inst.vcForWindow(window_id)) |v| @ptrCast(v) else null;
            const on_main = msg0(bool, objc.cls("NSThread"), "isMainThread");
            const ctx: native_plugins.InvokeContext = .{
                .window_id = window_id,
                .is_main_thread = if (on_main) 1 else 0,
                .view_controller = vc,
            };
            if (request_id.len != 0) {
                _ = inst.plugin_windows.add(request_id, window_id);
                inst.plugin_fallback_win = window_id;
            }
            ilog("[ios] nativePlugin invoke plugin={s} cmd={s} id={s} win={d} vc={s} main={s}", .{
                plugin, command, request_id, window_id, boolStr(vc != null), boolStr(on_main),
            });
            const res = native_plugins.invoke(alloc, plugin, command, payload, request_id, ctx) catch |e| {
                ilog("[ios] nativePlugin invoke failed: {s}", .{@errorName(e)});
                return e;
            };
            ilog("[ios] nativePlugin dispatched id={s} win={d}", .{ request_id, window_id });
            return res;
        }

        fn nativePluginEntry(_: *anyopaque, window_id: u32, alloc: std.mem.Allocator, action: []const u8, args_json: []const u8) anyerror![]u8 {
            const parsed = std.json.parseFromSlice(NativePluginArgs, alloc, args_json, .{ .ignore_unknown_fields = true }) catch
                return error.InvalidArgs;
            defer parsed.deinit();
            const a = parsed.value;
            if (std.mem.eql(u8, action, "list")) return native_plugins.list(alloc);
            if (std.mem.eql(u8, action, "invoke")) {
                return invokeNativePluginNow(alloc, window_id, a.plugin, a.command, a.payload, a.request_id);
            }
            return error.UnknownNativePluginAction;
        }

        // ------------------------------------------------------------------
        // v0.10.3：Keychain 加密 store（与 Android Keystore 对等）
        // ------------------------------------------------------------------
        /// v0.10.6：移动 JS 插件宿主启动脚本。返回 null 表示生成失败（已记日志），
        /// 此时页面照常工作，只是 `window.zilt.mobilePlugins` 不存在。
        fn pluginBootScript() ?[]u8 {
            const home_ns = NSHomeDirectory();
            const home = nsToUtf8(inst.alloc, home_ns) catch return null;
            defer inst.alloc.free(home);
            const root = std.fmt.allocPrint(inst.alloc, "{s}/Documents/{s}/plugins", .{ home, config.app_id }) catch return null;
            defer inst.alloc.free(root);
            return mobile_plugins.bootScript(fs_shared.sharedIo(), inst.alloc, root, pluginLog) catch |e| {
                ilog("[ios] plugin boot script failed: {s}", .{@errorName(e)});
                return null;
            };
        }

        fn pluginLog(msg: []const u8) void {
            ilog("{s}", .{msg});
        }

        fn initStorage() void {
            const home_ns = NSHomeDirectory();
            const home = nsToUtf8(inst.alloc, home_ns) catch return;
            defer inst.alloc.free(home);
            const root = std.fmt.allocPrint(inst.alloc, "{s}/Documents/{s}", .{ home, config.app_id }) catch return;
            defer inst.alloc.free(root);
            const secret_ops: ?mobile_store.SecretOps = if (config.store_encrypted) .{
                .ctx = @ptrCast(&inst),
                .get_fn = secretGet,
                .set_fn = secretSet,
                .delete_fn = secretDelete,
            } else null;
            inst.store = mobile_store.Session.init(inst.alloc, root, fileOps(), secret_ops) catch |err| blk: {
                ilog("[ios] store init failed: {s}", .{@errorName(err)});
                break :blk null;
            };
            if (inst.store != null) {
                ilog("[ios] store ready (encrypted={s})", .{boolStr(secret_ops != null)});
            }

            // v0.10.4：ACL 授权表（与 store.json 同根）。载入失败 → 空表，启用 ACL 时
            // fail-closed（与 Linux/Windows 载入失败同结果），不会因存储异常放开权限。
            if (std.fmt.allocPrint(inst.alloc, "{s}/acl.json", .{root})) |acl_path| {
                inst.acl.path = acl_path;
                inst.acl.ensureLoaded();
            } else |_| {}

            // v0.10.4：fs scope 根目录（Library/Caches、tmp 等不会自动存在）
            fs_shared.ensureRoots(fsEnv());
        }

        /// v0.10.4：ACL 授权表 IO（复用 store 的 Foundation 文本读写）。
        fn aclIo() acl_store.Io {
            return .{ .ctx = @ptrCast(&inst), .read_fn = readFile, .write_fn = writeFile };
        }

        /// v0.10.4：与 Linux / Windows 的 `aclAllowed` 同语义（委托 security.scopeAllowedWith）。
        fn aclAllowed(kind: []const u8, resource: []const u8) bool {
            return inst.acl.allowed(config.security, kind, resource);
        }

        // ------------------------------------------------------------------
        // v0.10.4：受限文件访问（`.fs`；此前 iOS 无任何 fs 分支）
        // ------------------------------------------------------------------

        /// 移动端 scope → 沙盒绝对路径（v0.10.4 决策：仅 app 私有目录 + temp）。
        ///   appData   → Documents/<app_id>      （与 store.json 同根）
        ///   appConfig → Library/Preferences/<app_id>
        ///   appCache  → Library/Caches/<app_id>
        ///   temp      → tmp/<app_id>
        /// 集合外 scope（documents/downloads/…）由 `fs_shared.mobile_scopes` 拦下，
        /// 返回 ScopeUnavailable——用户文件访问走 picker。
        fn fsRoot(_: *anyopaque, alloc: std.mem.Allocator, scope: fs_shared.fs_api.Scope) ?[]u8 {
            const home_ns = NSHomeDirectory();
            const home = nsToUtf8(alloc, home_ns) catch return null;
            defer alloc.free(home);
            return switch (scope) {
                .app_data => std.fmt.allocPrint(alloc, "{s}/Documents/{s}", .{ home, config.app_id }) catch null,
                .app_config => std.fmt.allocPrint(alloc, "{s}/Library/Preferences/{s}", .{ home, config.app_id }) catch null,
                .app_cache => std.fmt.allocPrint(alloc, "{s}/Library/Caches/{s}", .{ home, config.app_id }) catch null,
                .temp => std.fmt.allocPrint(alloc, "{s}/tmp/{s}", .{ home, config.app_id }) catch null,
                else => null,
            };
        }

        fn fsEnv() fs_shared.Env {
            return .{
                .alloc = inst.alloc,
                .ctx = @ptrCast(&inst),
                .resolve_root = fsRoot,
                .available = &fs_shared.mobile_scopes,
                .acl = &inst.acl,
                .security_options = config.security,
            };
        }

        fn fileOps() mobile_store.FileOps {
            return .{ .ctx = @ptrCast(&inst), .read_fn = readFile, .write_fn = writeFile, .mkdir_fn = mkdirPath };
        }

        fn readFile(_: *anyopaque, alloc: std.mem.Allocator, path: []const u8) ?[]u8 {
            const ns = objc.msgSend(*const fn (Id, Sel, Id, c_ulong, ?*?Id) callconv(.c) ?Id)(
                objc.cls("NSString"),
                objc.sel("stringWithContentsOfFile:encoding:error:"),
                objc.nsString(path.ptr, path.len),
                4,
                null,
            ) orelse return null;
            return nsToUtf8(alloc, ns) catch null;
        }

        fn writeFile(_: *anyopaque, path: []const u8, data: []const u8) bool {
            return objc.msgSend(*const fn (Id, Sel, Id, bool, c_ulong, ?*?Id) callconv(.c) bool)(
                objc.nsString(data.ptr, data.len),
                objc.sel("writeToFile:atomically:encoding:error:"),
                objc.nsString(path.ptr, path.len),
                true,
                4,
                null,
            );
        }

        fn mkdirPath(_: *anyopaque, path: []const u8) void {
            const fm = msg0(Id, objc.cls("NSFileManager"), "defaultManager");
            _ = objc.msgSend(*const fn (Id, Sel, Id, bool, ?Id, ?*?Id) callconv(.c) bool)(
                fm,
                objc.sel("createDirectoryAtPath:withIntermediateDirectories:attributes:error:"),
                objc.nsString(path.ptr, path.len),
                true,
                null,
                null,
            );
        }

        fn secretGet(_: *anyopaque, alloc: std.mem.Allocator, key: []const u8) ?[]u8 {
            return keychain.lookupValue(alloc, config.app_id, key);
        }

        fn secretSet(_: *anyopaque, key: []const u8, value: []const u8) anyerror!void {
            keychain.storeValue(config.app_id, key, value) catch |err| {
                ilog("[ios] keychain store failed: {s} status={d}", .{ @errorName(err), keychain.last_status });
                return err;
            };
            ilog("[ios] keychain store ok", .{});
        }

        fn secretDelete(_: *anyopaque, key: []const u8) bool {
            return keychain.deleteValue(config.app_id, key);
        }

        fn onDidFinishLaunching(_: Id, _: Sel, _: Id, options: ?Id) callconv(.c) bool {
            ilog("[ios] didFinishLaunching", .{});
            ensurePushCenterDelegate();
            // v0.9.4：冷启动深链——系统用 URL 拉起应用时，URL 在 launchOptions 里
            if (options) |opts| {
                if (msg1(?Id, opts, "objectForKey:", objc.nsStringZ("UIApplicationLaunchOptionsURLKey"))) |u| {
                    const cstr = objc.msgSend(*const fn (Id, Sel) callconv(.c) [*:0]const u8)(
                        msg0(Id, u, "absoluteString"),
                        objc.sel("UTF8String"),
                    );
                    const abs = std.mem.span(cstr);
                    inst.pending_deeplink = inst.alloc.dupe(u8, abs) catch null;
                    ilog("[ios] deeplink(cold) {s}", .{abs});
                }
            }
            // v0.10.8：窗口不再在这里建。有 UIScene 清单时，AppDelegate 的 window
            // 会被系统忽略；窗口统一由 ZiltSceneDelegate 在 willConnectToSession 里建。
            return true;
        }

        /// v0.10.10：窗口句柄——scene/window/vc/webview 一起登记，
        /// 事件与 modal 都按 window_id 找自己的 webview / VC。
        const SceneRow = struct {
            scene: Id,
            window: Id,
            vc: Id,
            window_id: u32,
            /// 该窗口的 webview（viewDidLoad 时填入；每个窗口各自一份）
            webview: ?Id = null,
            /// window.create 指定的入口 URL；null → 默认入口
            url: ?[]u8 = null,
        };

        /// v1.0.1-e：每窗数据存储选项（window.create({partition, incognito})）
        const WinProfile = struct {
            window_id: u32 = 0,
            partition: ?[]u8 = null,
            incognito: bool = false,
        };

        /// v0.10.8：scene 连接时建窗口。
        ///
        /// - 窗口按 scene 建（`initWithWindowScene:`），不再用 `UIScreen.mainScreen` 的尺寸；
        /// - v0.10.12：id 来自 `window.create` 预留（NSUserActivity）或从注册表分配
        ///   最小空闲 id；scenes / wins 表满（8）时不再创建未跟踪的窗口；
        /// - 冷启动深链在 scene 的 connectionOptions 里，补进 `pending_deeplink`，
        ///   由页面加载完成后统一补发（与 v0.9.4 的单窗口语义一致）。
        fn connectScene(self: *Self, scene: Id, options: ?Id) void {
            // v0.10.10：window.create 通过 NSUserActivity 把预留 id 与 URL 带过来；
            // 没带（系统自己建 scene / 冷启动）就分配空闲 id。
            var id: u32 = 0;
            var win_url: ?[]u8 = null;
            if (options) |opts| {
                if (self.sceneActivation(opts)) |act| {
                    if (self.activityU32(act, "ziltWinId")) |n| id = n;
                    if (self.activityStr(act, "ziltUrl")) |u| win_url = self.alloc.dupe(u8, u) catch null;
                    if (self.activityStr(act, "ziltTitle")) |t| ilog("[ios] scene title={s}", .{t});
                }
            }
            if (id == 0) {
                id = self.wins.allocate() catch |err| {
                    ilog("[ios] scene connect rejected: {s}", .{@errorName(err)});
                    return;
                };
            } else if (id > window_table.max_windows or self.scenes[id - 1] != null) {
                ilog("[ios] scene connect invalid id={d}", .{id});
                return;
            }
            if (self.scenes[id - 1] != null) {
                ilog("[ios] scene connect duplicate id={d}", .{id});
                return;
            }

            const window = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) Id)(
                msg0(Id, objc.cls("UIWindow"), "alloc"),
                objc.sel("initWithWindowScene:"),
                scene,
            );
            const vc = msg0(Id, msg0(Id, objc.cls("ZiltViewController"), "alloc"), "init");

            // 先登记窗口行，再设 rootViewController —— `viewDidLoad` 里要按 VC 反查
            // 自己的 window_id，并把 webview 挂到这一行上。
            self.scenes[id - 1] = .{
                .scene = scene,
                .window = window,
                .vc = vc,
                .window_id = id,
                .url = win_url,
            };

            // 首个窗口仍是"主窗口"：无窗口上下文的旧调用回落到它
            if (id == 1) {
                self.window = window;
                self.root_vc = vc;
            }

            _ = msg1(void, window, "setRootViewController:", vc);
            _ = msg0(void, window, "makeKeyAndVisible");

            const bounds = structMsg(Rect, window, "bounds");
            const w: u32 = @intFromFloat(bounds.size.width);
            const h: u32 = @intFromFloat(bounds.size.height);
            self.registerWindow(id, w, h) catch |err| {
                ilog("[ios] window register failed id={d}: {s}", .{ id, @errorName(err) });
            };
            ilog("[ios] scene willConnect id={d}", .{id});
            ilog("[ios] window created {d}x{d}", .{ w, h });

            if (options) |opts| self.captureSceneUrl(opts);
        }

        /// scene 连接时携带的 NSUserActivity（window.create 用它传 id/URL）
        fn sceneActivation(self: *Self, options: Id) ?Id {
            _ = self;
            const acts = msg0(?Id, options, "userActivities") orelse return null;
            return msg0(?Id, acts, "anyObject");
        }

        fn activityInfo(act: Id) ?Id {
            const info = msg0(?Id, act, "userInfo");
            return info;
        }

        fn activityStr(self: *Self, act: Id, key: [*:0]const u8) ?[]const u8 {
            _ = self;
            const info = activityInfo(act) orelse return null;
            const v = msg1(?Id, info, "objectForKey:", objc.nsStringZ(key)) orelse return null;
            const cstr = objc.msgSend(*const fn (Id, Sel) callconv(.c) [*:0]const u8)(
                v,
                objc.sel("UTF8String"),
            );
            const out = std.mem.span(cstr);
            if (out.len == 0) return null;
            return out;
        }

        fn activityU32(self: *Self, act: Id, key: [*:0]const u8) ?u32 {
            _ = self;
            const info = activityInfo(act) orelse return null;
            const v = msg1(?Id, info, "objectForKey:", objc.nsStringZ(key)) orelse return null;
            const n: c_int = msg0(c_int, v, "intValue");
            if (n <= 0) return null;
            return @intCast(n);
        }

        /// v0.10.11：优先走 Swift 薄封装（`ZiltSceneOpener.openScene:options:` → 公开 API
        /// `UISceneSessionActivationRequest(role:userActivity:options:)`）。
        /// 模板没带 Swift 文件（或系统 < iOS 17）时返回 false，由调用方回落。
        fn openSceneViaSwift(act: Id, req_opts: Id) bool {
            const cls = classIfExists("ZiltSceneOpener") orelse return false;
            if (!responds(cls, "openScene:options:")) return false;
            const ok = objc.msgSend(*const fn (Id, Sel, Id, Id) callconv(.c) bool)(
                cls, objc.sel("openScene:options:"), act, req_opts,
            );
            if (ok) ilog("[ios] scene activation via Swift shim", .{});
            return ok;
        }

        fn isPad() bool {
            const dev = msg0(Id, objc.cls("UIDevice"), "currentDevice");
            const idiom: c_long = msg0(c_long, dev, "userInterfaceIdiom");
            return idiom == 1; // UIUserInterfaceIdiomPad
        }

        fn classIfExists(name: [*:0]const u8) ?Id {
            const c = objc.objc_getClass(name) orelse return null;
            return c;
        }

        /// 实例方法探测（类对象上的 respondsToSelector: 只查类方法，会漏掉 init*）
        fn instancesRespond(cls: Id, name: [*:0]const u8) bool {
            return objc.msgSend(*const fn (Id, Sel, Sel) callconv(.c) bool)(
                cls, objc.sel("instancesRespondToSelector:"), objc.sel(name),
            );
        }

        /// 先问再发：场景激活 API 在不同 iOS 版本上被增删过，硬发未实现的选择器会直接崩。
        fn responds(obj: Id, name: [*:0]const u8) bool {
            return objc.msgSend(*const fn (Id, Sel, Sel) callconv(.c) bool)(
                obj, objc.sel("respondsToSelector:"), objc.sel(name),
            );
        }

        /// 当前活跃窗口所在的 UIWindowScene（多 scene 激活时作为 requestingScene）
        fn activeScene(self: *Self) ?Id {
            const row = self.rowForWindow(self.last_active_win) orelse return null;
            return msg0(?Id, row.window, "windowScene");
        }

        /// v0.10.10：`window.create` → 新 scene。
        ///
        /// iPhone 不支持第二 scene（同时只显示一个），这里如实返回 null（= `{id:null}`），
        /// 不伪造窗口；真多窗口只在 iPad / Mac Catalyst 生效。
        /// v0.10.12：scenes / wins 表满（8）时返回显式 `WindowLimitReached`
        /// （经 `window.create` reject 给前端，不再静默丢表）；id 由注册表分配并复用。
        fn spawnWindowImpl(_: *anyopaque, opts: ipc.WindowOptions) anyerror!?u32 {
            if (!isPad()) {
                ilog("[ios] window.create blocked: iPhone 单 scene", .{});
                return null;
            }
            const id = inst.wins.allocate() catch |err| {
                ilog("[ios] window.create rejected: {s}", .{@errorName(err)});
                return err;
            };
            var committed = false;
            defer if (!committed) inst.wins.release(id);
            inst.wins.register(id, opts.width, opts.height) catch |err| {
                ilog("[ios] window.register failed id={d}: {s}", .{ id, @errorName(err) });
                return err;
            };
            // v1.0.1-e：记录窗口数据分区 / 无痕（onViewDidLoad 建 WKWebView 时消费）
            inst.setWinProfile(id, opts.partition, opts.incognito);

            const raw_url = opts.url orelse entry_path;
            const rel = if (raw_url.len > 0 and raw_url[0] == '/') raw_url[1..] else raw_url;
            const url_str = if (std.mem.startsWith(u8, raw_url, "zilt://") or std.mem.startsWith(u8, raw_url, "http"))
                std.fmt.allocPrint(inst.alloc, "{s}", .{raw_url}) catch return null
            else
                std.fmt.allocPrint(inst.alloc, "{s}://{s}/{s}", .{ scheme, scheme_host, rel }) catch return null;
            defer inst.alloc.free(url_str);

            const act_alloc = msg0(Id, objc.cls("NSUserActivity"), "alloc");
            const act = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) Id)(
                act_alloc,
                objc.sel("initWithActivityType:"),
                objc.nsStringZ("app.zilt.window"),
            );
            if (@intFromPtr(act) == 0) return null;
            _ = msg1(void, act, "setTitle:", objc.nsString(opts.title.ptr, opts.title.len));

            const info = objc.allocInit(objc.cls("NSMutableDictionary"));
            const num = msg1(Id, objc.cls("NSNumber"), "numberWithInt:", @as(c_long, @intCast(id)));
            _ = objc.msgSend(*const fn (Id, Sel, Id, Id) callconv(.c) void)(
                info, objc.sel("setObject:forKey:"), num, objc.nsStringZ("ziltWinId"),
            );
            _ = objc.msgSend(*const fn (Id, Sel, Id, Id) callconv(.c) void)(
                info, objc.sel("setObject:forKey:"), objc.nsString(url_str.ptr, url_str.len), objc.nsStringZ("ziltUrl"),
            );
            _ = msg1(void, act, "setUserInfo:", info);
            const tcid = std.fmt.allocPrint(inst.alloc, "zilt-win-{d}", .{id}) catch return null;
            defer inst.alloc.free(tcid);
            _ = msg1(void, act, "setTargetContentIdentifier:", objc.nsString(tcid.ptr, tcid.len));

            const app = msg0(Id, objc.cls("UIApplication"), "sharedApplication");
            const req_opts = objc.allocInit(objc.cls("UISceneActivationRequestOptions"));
            if (inst.activeScene()) |sc| _ = msg1(void, req_opts, "setRequestingScene:", sc);

            var ok = openSceneViaSwift(act, req_opts);
            const req_cls_opt: ?Id = if (ok) null else classIfExists("UISceneSessionActivationRequest");
            if (req_cls_opt) |req_cls| {
                // Swift struct 在 ObjC 侧的选择器名不稳定，逐个探测后再发（硬发会崩）
                const role = objc.nsStringZ("UIWindowSceneSessionRoleApplication");
                var req: ?Id = null;
                if (responds(req_cls, "requestWithRole:userActivity:options:")) {
                    const r = objc.msgSend(*const fn (Id, Sel, Id, Id, Id) callconv(.c) Id)(
                        req_cls, objc.sel("requestWithRole:userActivity:options:"), role, act, req_opts,
                    );
                    if (@intFromPtr(r) != 0) req = r;
                } else if (responds(req_cls, "requestWithRole:userActivity:")) {
                    const r = objc.msgSend(*const fn (Id, Sel, Id, Id) callconv(.c) Id)(
                        req_cls, objc.sel("requestWithRole:userActivity:"), role, act,
                    );
                    if (@intFromPtr(r) != 0) req = r;
                } else if (instancesRespond(req_cls, "_initWithSession:role:")) {
                    // Apple 的 Swift `UISceneSessionActivationRequest(role:userActivity:options:)`
                    // 在 ObjC 侧只桥接成这个私有初始化器（方法表实测：只有 _initWithSession:role:
                    // 以及 role/session/userActivity/options 存取器）。session=nil + role 表示
                    // "按 role 新建会话"，正是 window.create 要的语义。
                    const r = objc.msgSend(*const fn (Id, Sel, ?Id, Id) callconv(.c) Id)(
                        msg0(Id, req_cls, "alloc"), objc.sel("_initWithSession:role:"), @as(?Id, null), role,
                    );
                    if (@intFromPtr(r) != 0) {
                        _ = msg1(void, r, "setUserActivity:", act);
                        _ = msg1(void, r, "setOptions:", req_opts);
                        req = r;
                    }
                } else {
                    ilog("[ios] scene api: role+act+opts={s} role+act={s} init={s} activate={s}", .{
                        boolStr(responds(req_cls, "requestWithRole:userActivity:options:")),
                        boolStr(responds(req_cls, "requestWithRole:userActivity:")),
                        boolStr(instancesRespond(req_cls, "initWithRole:userActivity:options:")),
                        boolStr(responds(app, "activateSceneSessionForRequest:errorHandler:")),
                    });
                    dumpSceneClsMethods(req_cls);
                    ilog("[ios] scene init private={s}", .{boolStr(instancesRespond(req_cls, "_initWithSession:role:"))});
                }
                if (req) |r| {
                    if (responds(app, "activateSceneSessionForRequest:errorHandler:")) {
                        _ = objc.msgSend(*const fn (Id, Sel, Id, ?Id) callconv(.c) void)(
                            app, objc.sel("activateSceneSessionForRequest:errorHandler:"), r, @as(?Id, null),
                        );
                        ok = true;
                    } else {
                        ilog("[ios] activateSceneSessionForRequest: missing", .{});
                    }
                }
            }
            if (!ok and responds(app, "requestSceneSessionActivation:userActivity:options:error:")) {
                // iOS 15/16 老 API（iOS 17+ 起标记 deprecated，新 SDK 运行时可能已移除）
                ok = objc.msgSend(*const fn (Id, Sel, ?Id, Id, Id, ?*?Id) callconv(.c) bool)(
                    app,
                    objc.sel("requestSceneSessionActivation:userActivity:options:error:"),
                    @as(?Id, null),
                    act,
                    req_opts,
                    null,
                );
            }
            if (!ok) {
                ilog("[ios] scene activation unavailable on this OS", .{});
                return null;
            }

            // 槽位已在分配时占用（`window.create` 返回后立刻 `window.list()` 就能看到）；
            // 这里只把返回给调用方的结果标记为已提交。
            committed = true;
            ilog("[ios] window.create id={d} url={s}", .{ id, url_str });
            return id;
        }

        /// v0.10.12：关闭即释放槽位与 id（`window.list` 立刻不再包含该窗口，
        /// 下一次 create 复用最小空闲 id）；scene 实际断开由系统异步完成，
        /// 若稍后触发 sceneDidDisconnect 因场景行已清空/已换新 scene 自然跳过。
        fn releaseClosedWindow(self: *Self, id: u32, scene: Id) void {
            if (self.rowForWindow(id)) |row| {
                if (row.scene == scene) {
                    // 兜底隐藏：iPad 多 scene 并发时 requestSceneSessionDestruction
                    // 的断开回调可能延迟/不触发，避免旧窗口残留可见
                    _ = msg1(void, row.window, "setHidden:", true);
                }
            }
            self.wins.release(id);
            if (id >= 1 and id <= window_table.max_windows) {
                self.scenes[id - 1] = null;
            }
            ilog("[ios] window.close released id={d} slot={d}", .{ id, id - 1 });
        }

        /// v0.10.10：`window.close` / `destroy` → requestSceneSessionDestruction
        fn windowImpl(_: *anyopaque, id: u32, cmd: ipc.WindowCmd) bool {
            switch (cmd) {
                .close, .destroy_win => {
                    const row = inst.rowForWindow(id) orelse return false;
                    const scene = row.scene;
                    const sess = msg0(?Id, scene, "session") orelse return false;
                    const app = msg0(Id, objc.cls("UIApplication"), "sharedApplication");
                    const req_opts = objc.allocInit(objc.cls("UISceneDestructionRequestOptions"));
                    var ok = false;
                    if (responds(app, "requestSceneSessionDestruction:options:error:")) {
                        ok = objc.msgSend(*const fn (Id, Sel, Id, Id, ?*?Id) callconv(.c) bool)(
                            app,
                            objc.sel("requestSceneSessionDestruction:options:error:"),
                            sess,
                            req_opts,
                            null,
                        );
                    } else if (responds(app, "requestSceneSessionDestruction:options:errorHandler:")) {
                        _ = objc.msgSend(*const fn (Id, Sel, Id, Id, ?Id) callconv(.c) void)(
                            app, objc.sel("requestSceneSessionDestruction:options:errorHandler:"), sess, req_opts, @as(?Id, null),
                        );
                        ok = true;
                    }
                    ilog("[ios] window.close id={d} ok={s}", .{ id, boolStr(ok) });
                    // 系统接受销毁请求（或 errorHandler 形态调用成功）即释放注册表槽位：
                    // 不依赖 sceneDidDisconnect 回调时机（iPad 多 scene 下可能延迟）
                    if (ok) inst.releaseClosedWindow(id, scene);
                    return ok;
                },
                else => return false,
            }
        }

        /// scene 连接参数里的首个 URL（深链冷启动/场景激活都会走这里）。
        fn captureSceneUrl(self: *Self, options: Id) void {
            const contexts = msg0(?Id, options, "URLContexts") orelse return;
            const ctx = msg0(?Id, contexts, "anyObject") orelse return;
            const url = msg0(?Id, ctx, "URL") orelse return;
            const cstr = objc.msgSend(*const fn (Id, Sel) callconv(.c) [*:0]const u8)(
                msg0(Id, url, "absoluteString"),
                objc.sel("UTF8String"),
            );
            const abs = std.mem.span(cstr);
            if (abs.len == 0) return;
            if (self.pending_deeplink) |old| self.alloc.free(old);
            self.pending_deeplink = self.alloc.dupe(u8, abs) catch null;
            ilog("[ios] deeplink(cold) {s}", .{abs});
        }

        fn windowIdForScene(self: *Self, scene: Id) ?u32 {
            for (self.scenes) |maybe| {
                const row = maybe orelse continue;
                if (row.scene == scene) return row.window_id;
            }
            return null;
        }

        /// v0.10.10：窗口句柄查询（vc / webview → window_id 反查，投递与 modal 都用它）
        /// v0.10.12：下标 = window_id - 1；越界/未占用返回 null。
        fn rowForWindow(self: *Self, id: u32) ?*SceneRow {
            if (id == 0 or id > window_table.max_windows) return null;
            if (self.scenes[id - 1]) |*row| return row;
            return null;
        }

        fn windowIdForVc(self: *Self, vc: Id) ?u32 {
            for (self.scenes) |maybe| {
                const row = maybe orelse continue;
                if (row.vc == vc) return row.window_id;
            }
            return null;
        }

        fn windowIdForWebview(self: *Self, wv: Id) ?u32 {
            for (self.scenes) |maybe| {
                const row = maybe orelse continue;
                if (row.webview) |w| {
                    if (w == wv) return row.window_id;
                }
            }
            return null;
        }

        /// 该窗口的 VC（picker / share / alert 都从它 present）；无则回落主窗口
        fn vcForWindow(self: *Self, window_id: u32) ?Id {
            if (self.rowForWindow(window_id)) |row| return row.vc;
            return self.root_vc;
        }

        fn webviewForWindow(self: *Self, window_id: u32) ?Id {
            const row = self.rowForWindow(window_id) orelse return null;
            return row.webview;
        }

        /// 只投递给指定窗口（找不到该窗口的 webview 就丢弃，绝不回落到别的窗口）
        fn deliverTo(self: *Self, window_id: u32, json: []const u8) void {
            const wv = self.webviewForWindow(window_id) orelse return;
            const script = std.fmt.allocPrint(self.alloc, "window.__ziltDeliver({s})", .{json}) catch return;
            defer self.alloc.free(script);
            _ = objc.msgSend(*const fn (Id, Sel, Id, ?Id) callconv(.c) void)(
                wv,
                objc.sel("evaluateJavaScript:completionHandler:"),
                objc.nsString(script.ptr, script.len),
                @as(?Id, null),
            );
        }

        /// 应用级事件（生命周期/深链）才广播给所有窗口
        fn broadcast(self: *Self, json: []const u8) void {
            for (self.scenes) |maybe| {
                const row = maybe orelse continue;
                if (row.webview == null) continue;
                self.deliverTo(row.window_id, json);
            }
        }

        fn setSceneState(self: *Self, scene: Id, visible: bool, focused: bool) void {
            const id = self.windowIdForScene(scene) orelse return;
            self.setWindowState(id, visible, focused);
        }

        fn sceneCount(self: *Self) usize {
            var n: usize = 0;
            for (self.scenes) |maybe| {
                if (maybe != null) n += 1;
            }
            return n;
        }

        fn dropScene(self: *Self, scene: Id) void {
            for (&self.scenes, 0..) |*maybe, i| {
                const row = maybe.* orelse continue;
                if (row.scene != scene) continue;
                const id = row.window_id;
                // v0.10.12：scene 断开即释放窗口槽与 id（下一次 create 可复用该 id）
                self.setWindowState(id, false, false);
                self.clearWinProfile(id);
                maybe.* = null;
                self.wins.release(id);
                ilog("[ios] scene disconnected id={d} slot={d} released", .{ id, i });
                return;
            }
        }

        /// 登记/更新窗口尺寸；表满（8）返回 `WindowLimitReached`（不静默丢弃）。
        fn registerWindow(self: *Self, id: u32, width: u32, height: u32) !void {
            try self.wins.register(id, width, height);
        }

        /// v1.0.1-e：全局 no-op block（`WKWebsiteDataStore` 异步删除/清理的 completion）。
        /// 与既有 `biometric_block` 同一模式：BLOCK_IS_GLOBAL，无捕获，永不 copy/dispose。
        const NoopBlock = extern struct {
            isa: ?*anyopaque,
            flags: c_int,
            reserved: c_int,
            invoke: *const fn (?*anyopaque, ?Id) callconv(.c) void,
            descriptor: *const BlockDescriptor,
        };
        const noop_block_descriptor = BlockDescriptor{ .reserved = 0, .size = @sizeOf(NoopBlock) };
        var noop_block_storage = NoopBlock{
            .isa = null,
            .flags = 1 << 28, // BLOCK_IS_GLOBAL
            .reserved = 0,
            .invoke = &onNoopBlockInvoke,
            .descriptor = &noop_block_descriptor,
        };
        fn onNoopBlockInvoke(_: ?*anyopaque, _: ?Id) callconv(.c) void {}
        fn noopBlock() *const anyopaque {
            if (noop_block_storage.isa == null) noop_block_storage.isa = @ptrCast(&_NSConcreteGlobalBlock);
            return @ptrCast(&noop_block_storage);
        }

        /// v1.0.1-e：记录窗口数据分区 / 无痕选项（释放旧值；空 partition 视为默认共享）。
        fn setWinProfile(self: *Self, id: u32, partition: ?[]const u8, incognito: bool) void {
            if (id < 1 or id > window_table.max_windows) return;
            const slot = &self.win_profiles[id - 1];
            if (slot.partition) |old| self.alloc.free(old);
            slot.* = .{
                .window_id = id,
                .partition = if (partition) |raw| (if (raw.len > 0) (self.alloc.dupe(u8, raw) catch null) else null) else null,
                .incognito = incognito,
            };
        }

        fn clearWinProfile(self: *Self, id: u32) void {
            if (id < 1 or id > window_table.max_windows) return;
            const slot = &self.win_profiles[id - 1];
            if (slot.partition) |old| self.alloc.free(old);
            slot.* = .{};
        }

        /// v1.0.1-e：把窗口的 partition / incognito 应用到 WKWebViewConfiguration。
        fn applyWindowProfile(self: *Self, cfg: Id, win_id: u32) void {
            if (win_id < 1 or win_id > window_table.max_windows) return;
            const pf = self.win_profiles[win_id - 1];
            if (pf.window_id != win_id) return;
            var store: ?Id = null;
            if (pf.incognito) {
                store = msg0(Id, objc.cls("WKWebsiteDataStore"), "nonPersistentDataStore");
            } else if (pf.partition) |raw| {
                if (raw.len > 0) {
                    const pname = profile.sanitizePartition(self.alloc, raw) catch null;
                    defer if (pname) |p| self.alloc.free(p);
                    if (pname) |p| store = self.dataStoreForIdentifier(profile.partitionUuid(config.app_id, p), "partition");
                }
            }
            if (store) |st| _ = msg1(void, cfg, "setWebsiteDataStore:", st);
        }

        /// WKWebsiteDataStore dataStoreForIdentifier:（iOS 17+）；低系统回退默认存储并记日志。
        fn dataStoreForIdentifier(_: *Self, uuid: [16]u8, tag: []const u8) ?Id {
            const cls = objc.cls("WKWebsiteDataStore");
            const sel_ident = objc.sel("dataStoreForIdentifier:");
            if (!classResponds(cls, sel_ident)) {
                ilog("[ios] dataStoreForIdentifier unavailable (iOS < 17?) tag={s}", .{tag});
                return null;
            }
            const uuid_cls = objc.objc_getClass("NSUUID") orelse return null;
            const ns_uuid = objc.msgSend(*const fn (Id, Sel, [*]const u8) callconv(.c) Id)(
                msg0(Id, uuid_cls, "alloc"),
                objc.sel("initWithUUIDBytes:"),
                &uuid,
            );
            const store = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) ?Id)(cls, sel_ident, ns_uuid);
            if (store == null) ilog("[ios] dataStoreForIdentifier nil tag={s}", .{tag});
            return store;
        }

        /// v1.0.1-e：删除持久化数据分区（removeDataStoreForIdentifier:completionHandler:）。
        fn removeDataStore(_: *Self, uuid: [16]u8, tag: []const u8) bool {
            const cls = objc.cls("WKWebsiteDataStore");
            const rm_sel = objc.sel("removeDataStoreForIdentifier:completionHandler:");
            if (!classResponds(cls, rm_sel)) {
                ilog("[ios] removeDataStoreForIdentifier unavailable tag={s}", .{tag});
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

        /// v1.0.1-e：清默认存储全部 Web 数据（allWebsiteDataTypes + 时间戳 0）。
        fn clearDefaultWebsiteData(_: *Self) bool {
            const cls = objc.cls("WKWebsiteDataStore");
            const rm_sel = objc.sel("removeDataOfTypes:modifiedSince:completionHandler:");
            if (objc.class_getInstanceMethod(cls, rm_sel) == null) {
                ilog("[ios] removeDataOfTypes unavailable", .{});
                return false;
            }
            const store = msg0(Id, cls, "defaultDataStore");
            const types = msg0(Id, cls, "allWebsiteDataTypes");
            const epoch = objc.msgSend(*const fn (objc.Class, objc.Sel, f64) callconv(.c) Id)(
                objc.cls("NSDate"), objc.sel("dateWithTimeIntervalSince1970:"), 0.0,
            );
            _ = objc.msgSend(*const fn (Id, Sel, Id, Id, ?*const anyopaque) callconv(.c) void)(
                store, rm_sel, types, epoch, noopBlock(),
            );
            ilog("[ios] default website data cleared", .{});
            return true;
        }

        /// v1.0.1-e：webview 请求（当前只支持 clearStorage 的分区/全量数据清理；
        /// 其余请求返回 WebViewNotAvailable，与实现前一致）。
        fn webviewRequestImpl(_: *anyopaque, window_id: u32, alloc: std.mem.Allocator, req: webview.Request) anyerror![]u8 {
            _ = window_id;
            switch (req) {
                .clear_storage => |cs| {
                    if (cs.partition) |raw| {
                        if (raw.len > 0) {
                            if (!profile.validPartitionName(raw)) return error.InvalidPartitionName;
                            const pname = profile.sanitizePartition(alloc, raw) catch return error.OutOfMemory;
                            defer alloc.free(pname);
                            if (!inst.removeDataStore(profile.partitionUuid(config.app_id, pname), pname)) return error.DataStoreUnavailable;
                            ilog("[ios] partition '{s}' data store removed", .{pname});
                            return alloc.dupe(u8, "{}");
                        }
                    }
                    if (!inst.clearDefaultWebsiteData()) return error.DataStoreUnavailable;
                    return alloc.dupe(u8, "{}");
                },
                else => return error.WebViewNotAvailable,
            }
        }

        fn setWindowState(self: *Self, id: u32, visible: bool, focused: bool) void {
            _ = self.wins.setState(id, visible, focused);
        }

        /// `window.list()` → 真实窗口数组；单窗口查询返回对象。
        fn windowQueryEntry(backend: *anyopaque, window_id: u32, alloc: std.mem.Allocator) ?[]u8 {
            const self: *Self = @ptrCast(@alignCast(backend));
            if (window_id == ipc.WINDOW_LIST_ALL) {
                var out: std.ArrayListUnmanaged(u8) = .empty;
                errdefer out.deinit(alloc);
                out.append(alloc, '[') catch return null;
                var emitted: usize = 0;
                for (self.wins.slots) |maybe| {
                    const row = maybe orelse continue;
                    if (emitted > 0) out.append(alloc, ',') catch return null;
                    emitted += 1;
                    const js = std.fmt.allocPrint(
                        alloc,
                        "{{\"id\":{d},\"width\":{d},\"height\":{d},\"visible\":{s},\"focused\":{s},\"title\":{f}}}",
                        .{ row.id, row.width, row.height, boolStr(row.visible), boolStr(row.focused), std.json.fmt(config.title, .{}) },
                    ) catch return null;
                    defer alloc.free(js);
                    out.appendSlice(alloc, js) catch return null;
                }
                out.append(alloc, ']') catch return null;
                return out.toOwnedSlice(alloc) catch null;
            }
            const row = self.wins.getConst(window_id) orelse return null;
            return std.fmt.allocPrint(
                alloc,
                "{{\"id\":{d},\"width\":{d},\"height\":{d},\"visible\":{s},\"focused\":{s},\"title\":{f}}}",
                .{ row.id, row.width, row.height, boolStr(row.visible), boolStr(row.focused), std.json.fmt(config.title, .{}) },
            ) catch null;
        }

        fn onViewDidLoad(self: Id, _: Sel) callconv(.c) void {
            const view = msg0(Id, self, "view");
            const bounds = structMsg(Rect, view, "bounds");
            // v0.10.10：webview 挂到自己的窗口行；找不到行（异常路径）才回落到首窗口
            const self_win: u32 = inst.windowIdForVc(self) orelse 1;

            const cfg = msg0(Id, msg0(Id, objc.cls("WKWebViewConfiguration"), "alloc"), "init");
            // v1.0.1-e：每窗数据分区 / 无痕（WKWebsiteDataStore；macOS 14+/iOS 17+）
            inst.applyWindowProfile(cfg, self_win);
            const ucc = objc.allocInit(objc.cls("WKUserContentController"));

            // runtime.js：与桌面完全同一份（transport 判定靠 window.webkit，iOS 天然满足）
            const us = objc.msgSend(*const fn (Id, Sel, Id, c_long, bool) callconv(.c) Id)(
                msg0(Id, objc.cls("WKUserScript"), "alloc"),
                objc.sel("initWithSource:injectionTime:forMainFrameOnly:"),
                objc.nsString(ipc.runtime_js.ptr, ipc.runtime_js.len),
                0, // WKUserScriptInjectionTimeAtDocumentStart
                false,
            );
            _ = msg1(void, ucc, "addUserScript:", us);

            // v0.10.6：移动 JS 插件宿主（选型 C，见 docs/ZILT.md §6.9）。
            // 必须在 runtime_js 之后注入——它要给 window.zilt.invoke 挂插件路由。
            // 插件目录 `<appData>/plugins/*/zilt-mobile-plugin.json`；目录不存在时是空清单。
            if (pluginBootScript()) |src| {
                defer inst.alloc.free(src);
                const us2 = objc.msgSend(*const fn (Id, Sel, Id, c_long, bool) callconv(.c) Id)(
                    msg0(Id, objc.cls("WKUserScript"), "alloc"),
                    objc.sel("initWithSource:injectionTime:forMainFrameOnly:"),
                    objc.nsString(src.ptr, src.len),
                    0, // AtDocumentStart
                    false,
                );
                _ = msg1(void, ucc, "addUserScript:", us2);
            }

            _ = objc.msgSend(*const fn (Id, Sel, Id, Id) callconv(.c) void)(
                ucc,
                objc.sel("addScriptMessageHandler:name:"),
                objc.allocInit(objc.cls("ZiltMessageHandler")),
                objc.nsStringZ("zilt"),
            );
            _ = msg1(void, cfg, "setUserContentController:", ucc);
            _ = objc.msgSend(*const fn (Id, Sel, Id, Id) callconv(.c) void)(
                cfg,
                objc.sel("setURLSchemeHandler:forURLScheme:"),
                objc.allocInit(objc.cls("ZiltSchemeHandler")),
                objc.nsStringZ(scheme),
            );

            const wv = objc.msgSend(*const fn (Id, Sel, Rect, Id) callconv(.c) Id)(
                msg0(Id, objc.cls("WKWebView"), "alloc"),
                objc.sel("initWithFrame:configuration:"),
                bounds,
                cfg,
            );
            _ = msg1(void, wv, "setNavigationDelegate:", objc.allocInit(objc.cls("ZiltNavigationDelegate")));
            // UIViewAutoresizingFlexibleWidth(2) | FlexibleHeight(16)
            _ = objc.msgSend(*const fn (Id, Sel, c_ulong) callconv(.c) void)(wv, objc.sel("setAutoresizingMask:"), 18);
            _ = msg1(void, view, "addSubview:", wv);
            inst.webview = wv;
            if (inst.rowForWindow(self_win)) |row| row.webview = wv;
            ilog("[ios] webview created win={d}", .{self_win});

            const win_url: ?[]const u8 = if (inst.rowForWindow(self_win)) |row| row.url else null;
            const url_str = if (win_url) |u|
                std.fmt.allocPrint(inst.alloc, "{s}", .{u}) catch return
            else if (devUrlOverride()) |u| blk: {
                ilog("[ios] dev url {s}", .{u});
                break :blk u;
            } else
                std.fmt.allocPrint(inst.alloc, "{s}://{s}{s}", .{ scheme, scheme_host, entry_path }) catch return;
            defer inst.alloc.free(url_str);
            const nsurl = msg1(Id, objc.cls("NSURL"), "URLWithString:", objc.nsString(url_str.ptr, url_str.len));
            const req = msg1(Id, objc.cls("NSURLRequest"), "requestWithURL:", nsurl);
            _ = msg1(void, wv, "loadRequest:", req);
            ilog("[ios] loading {s}", .{url_str});
            layoutWebview(self);
            const ins = structMsg(Insets, view, "safeAreaInsets");
            ilog("[ios] safe area top={d} bottom={d} left={d} right={d}", .{
                @as(i64, @intFromFloat(ins.top)),  @as(i64, @intFromFloat(ins.bottom)),
                @as(i64, @intFromFloat(ins.left)), @as(i64, @intFromFloat(ins.right)),
            });
            ilog("[ios] orientation {s} ({d}x{d})", .{
                if (bounds.size.width > bounds.size.height) "landscape" else "portrait",
                @as(i64, @intFromFloat(bounds.size.width)),
                @as(i64, @intFromFloat(bounds.size.height)),
            });
            const tc = msg0(Id, self, "traitCollection");
            const style: c_long = msg0(c_long, tc, "userInterfaceStyle");
            ilog("[ios] trait dark={s} (style={d})", .{ boolStr(style == 2), style });
        }

        // ------------------------------------------------------------------
        // v0.9.4：深链（`xcrun simctl openurl booted "zilt://app/..."`）
        // ------------------------------------------------------------------
        fn onOpenUrl(_: Id, _: Sel, _: Id, url: Id, _: Id) callconv(.c) bool {
            const cstr = objc.msgSend(*const fn (Id, Sel) callconv(.c) [*:0]const u8)(
                msg0(Id, url, "absoluteString"),
                objc.sel("UTF8String"),
            );
            const abs = std.mem.span(cstr);
            ilog("[ios] deeplink {s}", .{abs});
            // 转发给前端（与桌面 deepLink 事件同名同载荷）
            var arena = std.heap.ArenaAllocator.init(inst.alloc);
            defer arena.deinit();
            const payload = std.fmt.allocPrint(arena.allocator(), "{{\"url\":\"{s}\"}}", .{abs}) catch return true;
            const ev = ipc.encodeEvent(arena.allocator(), "deepLink", payload) catch return true;
            deliver(ev);
            return true;
        }

        // ------------------------------------------------------------------
        // v0.9.2：生命周期 / 安全区 / 旋转 / 明暗
        // ------------------------------------------------------------------
        // v0.10.8：窗口级状态改由 scene 回调维护；AppDelegate 只负责应用级事件。
        fn onSceneWillConnect(_: Id, _: Sel, scene: Id, _: Id, options: ?Id) callconv(.c) void {
            inst.connectScene(scene, options);
        }
        fn onSceneDisconnect(_: Id, _: Sel, scene: Id) callconv(.c) void {
            inst.dropScene(scene);
        }
        fn onSceneDidBecomeActive(_: Id, _: Sel, scene: Id) callconv(.c) void {
            inst.setSceneState(scene, true, true);
            if (inst.windowIdForScene(scene)) |id| inst.last_active_win = id;
        }
        fn onSceneWillResignActive(_: Id, _: Sel, scene: Id) callconv(.c) void {
            inst.setSceneState(scene, true, false);
        }
        fn onSceneDidEnterBackground(_: Id, _: Sel, scene: Id) callconv(.c) void {
            inst.setSceneState(scene, false, false);
        }
        fn onSceneWillEnterForeground(_: Id, _: Sel, scene: Id) callconv(.c) void {
            inst.setSceneState(scene, true, false);
        }

        fn onEnterBackground(_: Id, _: Sel, _: Id) callconv(.c) void {
            ilog("[ios] lifecycle background", .{});
            emitEvent("mobileLifecycle", "{\"state\":\"background\"}");
        }
        fn onEnterForeground(_: Id, _: Sel, _: Id) callconv(.c) void {
            ilog("[ios] lifecycle foreground", .{});
            emitEvent("mobileLifecycle", "{\"state\":\"foreground\"}");
        }
        fn onBecomeActive(_: Id, _: Sel, _: Id) callconv(.c) void {
            ilog("[ios] lifecycle active", .{});
            emitEvent("mobileLifecycle", "{\"state\":\"active\"}");
        }
        fn onResignActive(_: Id, _: Sel, _: Id) callconv(.c) void {
            ilog("[ios] lifecycle inactive", .{});
            emitEvent("mobileLifecycle", "{\"state\":\"inactive\"}");
        }
        fn onMemoryWarning(_: Id, _: Sel, _: Id) callconv(.c) void {
            ilog("[ios] memory warning", .{});
        }

        fn onSafeAreaChanged(self: Id, _: Sel) callconv(.c) void {
            layoutWebview(self);
            const view = msg0(Id, self, "view");
            const ins = structMsg(Insets, view, "safeAreaInsets");
            ilog("[ios] safe area top={d} bottom={d} left={d} right={d}", .{
                @as(i64, @intFromFloat(ins.top)),  @as(i64, @intFromFloat(ins.bottom)),
                @as(i64, @intFromFloat(ins.left)), @as(i64, @intFromFloat(ins.right)),
            });
            const payload = std.fmt.allocPrint(inst.alloc, "{{\"top\":{d},\"right\":{d},\"bottom\":{d},\"left\":{d}}}", .{
                @as(i64, @intFromFloat(ins.top)),    @as(i64, @intFromFloat(ins.right)),
                @as(i64, @intFromFloat(ins.bottom)), @as(i64, @intFromFloat(ins.left)),
            }) catch return;
            defer inst.alloc.free(payload);
            emitEventTo(inst.windowIdForVc(self) orelse 1, "safeAreaChanged", payload);
            applySafeAreaJsFor(inst.windowIdForVc(self) orelse 1);
        }

        fn onTransition(self: Id, _: Sel, size: Size, _: Id) callconv(.c) void {
            ilog("[ios] rotate to {d}x{d}", .{
                @as(i64, @intFromFloat(size.width)), @as(i64, @intFromFloat(size.height)),
            });
            const win = inst.windowIdForVc(self) orelse 1;
            layoutWebview(self);
            inst.registerWindow(win, @intFromFloat(size.width), @intFromFloat(size.height)) catch {};
            emitEventTo(
                win,
                "orientationChanged",
                if (size.width > size.height) "{\"orientation\":\"landscape\"}" else "{\"orientation\":\"portrait\"}",
            );
        }

        fn onTraitChanged(self: Id, _: Sel, prev: Id) callconv(.c) void {
            _ = prev;
            const tc = msg0(Id, self, "traitCollection");
            const style: c_long = msg0(c_long, tc, "userInterfaceStyle");
            ilog("[ios] trait dark={s} (style={d})", .{ boolStr(style == 2), style });
            emitEventTo(
                inst.windowIdForVc(self) orelse 1,
                "themeChanged",
                if (style == 2) "{\"appearance\":\"dark\"}" else "{\"appearance\":\"light\"}",
            );
        }

        /// v0.10.3：把当前安全区写入 `window.__ziltSafeArea`（与 Android 同名）。
        fn applySafeAreaJsFor(window_id: u32) void {
            const wv = inst.webviewForWindow(window_id) orelse return;
            const root = inst.vcForWindow(window_id) orelse return;
            const view = msg0(Id, root, "view");
            const ins = structMsg(Insets, view, "safeAreaInsets");
            const js = std.fmt.allocPrint(
                inst.alloc,
                "window.__ziltSafeArea={{\"top\":{d},\"right\":{d},\"bottom\":{d},\"left\":{d}}}",
                .{
                    @as(i64, @intFromFloat(ins.top)),    @as(i64, @intFromFloat(ins.right)),
                    @as(i64, @intFromFloat(ins.bottom)), @as(i64, @intFromFloat(ins.left)),
                },
            ) catch return;
            defer inst.alloc.free(js);
            _ = objc.msgSend(*const fn (Id, Sel, Id, ?Id) callconv(.c) void)(
                wv,
                objc.sel("evaluateJavaScript:completionHandler:"),
                objc.nsString(js.ptr, js.len),
                @as(?Id, null),
            );
        }

        /// 把 WebView 铺到安全区内（刘海/Home Indicator 之外）。
        fn layoutWebview(self: Id) void {
            const win = inst.windowIdForVc(self) orelse 1;
            const wv = inst.webviewForWindow(win) orelse return;
            const view = msg0(Id, self, "view");
            const b = structMsg(Rect, view, "bounds");
            const ins = structMsg(Insets, view, "safeAreaInsets");
            const frame = Rect{
                .origin = .{ .x = ins.left, .y = ins.top },
                .size = .{
                    .width = @max(0, b.size.width - ins.left - ins.right),
                    .height = @max(0, b.size.height - ins.top - ins.bottom),
                },
            };
            _ = objc.msgSend(*const fn (Id, Sel, Rect) callconv(.c) void)(wv, objc.sel("setFrame:"), frame);
        }

        fn onNavigateFinish(_: Id, _: Sel, wv: Id, _: Id) callconv(.c) void {
            const window_id = inst.windowIdForWebview(wv) orelse 1;
            inst.navigated = true;
            ilog("[ios] page loaded win={d}", .{window_id});
            // v0.9.4：冷启动深链在页面就绪后补发，避免 JS 还没订阅就丢事件
            if (inst.pending_deeplink) |url| {
                defer {
                    inst.alloc.free(url);
                    inst.pending_deeplink = null;
                }
                var arena = std.heap.ArenaAllocator.init(inst.alloc);
                defer arena.deinit();
                const payload = std.fmt.allocPrint(arena.allocator(), "{{\"url\":\"{s}\"}}", .{url}) catch null;
                if (payload) |p| {
                    if (ipc.encodeEvent(arena.allocator(), "deepLink", p) catch null) |ev| deliver(ev);
                }
            }
            // v0.10.3：初始安全区写入 window.__ziltSafeArea（与 Android 同名）
            applySafeAreaJsFor(window_id);
            // v0.9.1：注入探针 → invoke greet → 事件回传 → 这里断言往返。
            // v0.10.10：`window.create` 开的窗口只跑"标记"脚本（统计事件泄漏），
            // 主探针只给首窗口 inject 一次——否则会像 Android 那样递归开窗。
            const is_extra_win = if (inst.rowForWindow(window_id)) |row| row.url != null else false;
            if (is_extra_win) {
                _ = objc.msgSend(*const fn (Id, Sel, Id, ?Id) callconv(.c) void)(
                    wv,
                    objc.sel("evaluateJavaScript:completionHandler:"),
                    objc.nsString(extra_probe_js.ptr, extra_probe_js.len),
                    @as(?Id, null),
                );
                return;
            }
            if (window_id != 1 or inst.probe_started) return;
            inst.probe_started = true;
            // v0.12.2：探针的对话框段只在原生配置了自动响应脚本（ZILT_DIALOG_AUTO）时执行，
            // 避免普通启动/本地调试卡在无人点击的模态框上。
            const auto_flag = if (dialogAutoEnv() != null) "true" else "false";
            const probe_script = std.fmt.allocPrint(inst.alloc, "window.__ziltDialogAuto = {s};\n{s}", .{ auto_flag, probe_js }) catch null;
            const probe_src: []const u8 = if (probe_script) |s| s else probe_js;
            defer if (probe_script) |s| inst.alloc.free(s);
            _ = objc.msgSend(*const fn (Id, Sel, Id, ?Id) callconv(.c) void)(
                wv,
                objc.sel("evaluateJavaScript:completionHandler:"),
                objc.nsString(probe_src.ptr, probe_src.len),
                @as(?Id, null),
            );
        }

        // ------------------------------------------------------------------
        // 资产（WKURLSchemeHandler）
        // ------------------------------------------------------------------
        fn onStartTask(_: Id, _: Sel, _: Id, task: Id) callconv(.c) void {
            const req = msg0(Id, task, "request");
            const url = msg0(Id, req, "URL");
            const cstr = objc.msgSend(*const fn (Id, Sel) callconv(.c) [*:0]const u8)(
                msg0(Id, url, "absoluteString"),
                objc.sel("UTF8String"),
            );
            const raw_url = std.mem.span(cstr);
            const raw_path = asset_routes.pathFromCustomScheme(raw_url, scheme) orelse entry_path;
            const path = asset_routes.decodePath(inst.alloc, raw_path) catch {
                respond(task, url, "text/plain; charset=utf-8", "bad request path");
                return;
            };
            defer inst.alloc.free(path);

            if (findAsset(path)) |body| {
                ilog("[assets] {s} -> 200 ({s}) {d} bytes", .{ path, asset_routes.contentTypeOf(path), body.len });
                respond(task, url, asset_routes.contentTypeOf(path), body);
            } else {
                ilog("[assets] {s} -> 404", .{path});
                respond(task, url, "text/plain; charset=utf-8", "not found");
            }
        }

        fn onStopTask(_: Id, _: Sel, _: Id, _: Id) callconv(.c) void {}

        fn findAsset(path: []const u8) ?[]const u8 {
            var cands = asset_routes.Candidates.init(inst.alloc, path, true) catch return null;
            defer cands.deinit();
            for (cands.paths) |maybe| {
                const route = maybe orelse continue;
                for (config.assets) |asset| {
                    if (!std.mem.eql(u8, asset.path, route)) continue;
                    return switch (asset.encoding) {
                        .identity => asset.content,
                        .gzip => decompress(route, asset.content) orelse continue,
                    };
                }
            }
            return null;
        }

        fn decompress(path: []const u8, gz: []const u8) ?[]const u8 {
            if (inst.assets.get(path)) |raw| return raw;
            const raw = inflate.gunzip(inst.alloc, gz) catch return null;
            const key = inst.alloc.dupe(u8, path) catch {
                inst.alloc.free(raw);
                return null;
            };
            inst.assets.put(inst.alloc, key, raw) catch {
                inst.alloc.free(key);
                inst.alloc.free(raw);
                return null;
            };
            return raw;
        }

        fn respond(task: Id, url: Id, mime: []const u8, body: []const u8) void {
            // 用 NSHTTPURLResponse 显式给 Content-Type：只带 NSURLResponse 的 MIME
            // 在 iOS 上会被 WebKit 当成纯文本渲染（CI 截图实证：页面显示 HTML 源码）。
            const headers = objc.allocInit(objc.cls("NSMutableDictionary"));
            _ = objc.msgSend(*const fn (Id, Sel, Id, Id) callconv(.c) void)(
                headers,
                objc.sel("setObject:forKey:"),
                objc.nsString(mime.ptr, mime.len),
                objc.nsStringZ("Content-Type"),
            );
            var len_buf: [24]u8 = undefined;
            const len_str = std.fmt.bufPrint(&len_buf, "{d}", .{body.len}) catch "0";
            _ = objc.msgSend(*const fn (Id, Sel, Id, Id) callconv(.c) void)(
                headers,
                objc.sel("setObject:forKey:"),
                objc.nsString(len_str.ptr, len_str.len),
                objc.nsStringZ("Content-Length"),
            );
            const resp = objc.msgSend(*const fn (Id, Sel, Id, c_long, Id, Id) callconv(.c) Id)(
                msg0(Id, objc.cls("NSHTTPURLResponse"), "alloc"),
                objc.sel("initWithURL:statusCode:HTTPVersion:headerFields:"),
                url,
                200,
                objc.nsStringZ("HTTP/1.1"),
                headers,
            );
            _ = msg1(void, task, "didReceiveResponse:", resp);
            _ = msg1(void, task, "didReceiveData:", objc.nsData(body.ptr, body.len));
            _ = msg0(void, task, "didFinish");
        }

        // ------------------------------------------------------------------
        // IPC
        // ------------------------------------------------------------------
        fn onScriptMessage(_: Id, _: Sel, _: Id, message: Id) callconv(.c) void {
            const body = msg0(Id, message, "body");
            const json = objc.jsonFromId(inst.alloc, body) orelse return;
            defer inst.alloc.free(json);
            // v0.10.10：按消息来源 webview 定位窗口，后续 resolve/reject/事件都回这个窗口
            const src_wv = msg0(?Id, message, "webView");
            const window_id = if (src_wv) |wv| (inst.windowIdForWebview(wv) orelse 1) else 1;
            handleRaw(json, window_id);
        }

        fn handleRaw(raw: []const u8, window_id: u32) void {
            var decoded = ipc.decode(inst.alloc, raw) catch return;
            defer decoded.deinit();
            switch (decoded.msg) {
                .invoke => |inv| {
                    ilog("[ios] ipc invoke {s} id={d}", .{ inv.method, inv.id });
                    var arena = std.heap.ArenaAllocator.init(inst.alloc);
                    defer arena.deinit();
                    const ctx = context(arena.allocator(), window_id);
                    const result: []const u8 = blk: {
                        if (builtin_cmds.dispatch(ctx, inv.method, inv.args_json)) |maybe| {
                            if (maybe) |json| break :blk json;
                        } else |err| {
                            ilog("[ios] builtin {s} failed: {s}", .{ inv.method, @errorName(err) });
                            rejectTo(window_id, inv.id, @errorName(err));
                            return;
                        }
                        break :blk ipc.dispatch(config.commands, ctx, inv.method, inv.args_json) catch |err| {
                            ilog("[ios] invoke {s} failed: {s}", .{ inv.method, @errorName(err) });
                            rejectTo(window_id, inv.id, @errorName(err));
                            return;
                        };
                    };
                    const resp = ipc.encodeResolve(inst.alloc, inv.id, result) catch return;
                    defer inst.alloc.free(resp);
                    inst.deliverTo(window_id, resp);
                },
                .event => |ev| {
                    if (std.mem.eql(u8, ev.name, "__zilt.win2Marker")) {
                        ilog("[ios] win2 marker win={d} href={s} leaked={s}", .{
                            window_id,
                            jsonField(ev.payload_json, "href"),
                            jsonField(ev.payload_json, "leaked"),
                        });
                        return;
                    }
                    if (std.mem.eql(u8, ev.name, "__zilt.iosProbe")) {
                        inst.ipc_ok = std.mem.indexOf(u8, ev.payload_json, "Hello, ios!") != null;
                        ilog("[ios] ipc roundtrip greet={s}", .{boolStr(inst.ipc_ok)});
                        ilog("[ios] dom title={s} href={s}", .{
                            jsonField(ev.payload_json, "title"),
                            jsonField(ev.payload_json, "href"),
                        });
                        ilog("[ios] clipboard={s}", .{jsonField(ev.payload_json, "clip")});
                        ilog("[ios] clipHtmlOk={s} bioStatusFields={s} pickerApiOk={s}", .{
                            jsonField(ev.payload_json, "clipHtmlOk"),
                            jsonField(ev.payload_json, "bioStatusFields"),
                            jsonField(ev.payload_json, "pickerApiOk"),
                        });
                        ilog("[ios] barcode api={s}", .{jsonField(ev.payload_json, "barcodeApiOk")});
                        ilog("[ios] nfc api={s}", .{jsonField(ev.payload_json, "nfcApiOk")});
                        ilog("[ios] push api={s}", .{jsonField(ev.payload_json, "pushApiOk")});
                        ilog("[ios] sql ok={s} err={s}", .{
                            jsonField(ev.payload_json, "sqlOk"),
                            jsonField(ev.payload_json, "sqlErr"),
                        });
                        ilog("[ios] ws ok={s} err={s}", .{
                            jsonField(ev.payload_json, "wsOk"),
                            jsonField(ev.payload_json, "wsErr"),
                        });
                        ilog("[ios] dialog api={s}", .{jsonField(ev.payload_json, "dialogApiOk")});
                        ilog("[ios] dialog ok={s} err={s}", .{
                            jsonField(ev.payload_json, "dialogOk"),
                            jsonField(ev.payload_json, "dialogErr"),
                        });
                        ilog("[ios] sysinfo {s} {s}", .{
                            jsonField(ev.payload_json, "osName"),
                            jsonField(ev.payload_json, "osVersion"),
                        });
                        ilog("[ios] battery level={s} state={s} camera={s} mic={s}", .{
                            jsonField(ev.payload_json, "batteryLevel"),
                            jsonField(ev.payload_json, "batteryState"),
                            jsonField(ev.payload_json, "cameraPerm"),
                            jsonField(ev.payload_json, "micPerm"),
                        });
                        ilog("[ios] store ok={s}", .{jsonField(ev.payload_json, "storeOk")});
                        ilog("[ios] orientation {s} dark={s}", .{
                            jsonField(ev.payload_json, "orientation"),
                            jsonField(ev.payload_json, "dark"),
                        });
                        ilog("[ios] safe area probe top={s} bottom={s}", .{
                            jsonField(ev.payload_json, "safeTop"),
                            jsonField(ev.payload_json, "safeBottom"),
                        });
                        ilog("[ios] geoWired={s}", .{jsonField(ev.payload_json, "geoWired")});
                        ilog("[ios] bioWired={s} bioAvail={s}", .{
                            jsonField(ev.payload_json, "bioWired"), jsonField(ev.payload_json, "bioAvail"),
                        });
                        ilog("[ios] nativeOk={s} nativeList={s} nativeErr={s}", .{
                            jsonField(ev.payload_json, "nativeOk"),  jsonField(ev.payload_json, "nativeList"),
                            jsonField(ev.payload_json, "nativeErr"),
                        });
                        // v0.12.3：原生插件窗口上下文 + 旧 ABI 兼容
                        ilog("[ios] nativeCtx ok={s} legacyOk={s} ctx={s}", .{
                            jsonField(ev.payload_json, "nativeCtxOk"), jsonField(ev.payload_json, "legacyOk"),
                            jsonField(ev.payload_json, "nativeCtx"),
                        });
                        ilog("[ios] winListOk={s} winList={s}", .{
                            jsonField(ev.payload_json, "winListOk"), jsonField(ev.payload_json, "winList"),
                        });
                        ilog("[ios] winSingleOk={s} winGhostOk={s} winCreateBlocked={s} evtOnceOk={s}", .{
                            jsonField(ev.payload_json, "winSingleOk"),      jsonField(ev.payload_json, "winGhostOk"),
                            jsonField(ev.payload_json, "winCreateBlocked"), jsonField(ev.payload_json, "evtOnceOk"),
                        });
                        ilog("[ios] winMode={s} createdId={s} win2Ok={s} state2Ok={s}", .{
                            jsonField(ev.payload_json, "winMode"),  jsonField(ev.payload_json, "createdId"),
                            jsonField(ev.payload_json, "win2Ok"),   jsonField(ev.payload_json, "state2Ok"),
                        });
                        ilog("[ios] winSingleBlocked={s} winLimitOk={s} winReuseOk={s} winFullCount={s} winLimitErr={s} reusedId={s}", .{
                            jsonField(ev.payload_json, "winSingleBlocked"), jsonField(ev.payload_json, "winLimitOk"),
                            jsonField(ev.payload_json, "winReuseOk"),      jsonField(ev.payload_json, "winFullCount"),
                            jsonField(ev.payload_json, "winLimitErr"),     jsonField(ev.payload_json, "reusedId"),
                        });
                        ilog("[ios] scene count={d} windows={d}", .{ inst.sceneCount(), inst.wins.count() });
                        ilog("[ios] afterList={s}", .{jsonField(ev.payload_json, "afterList")});
                        ilog("[ios] shareOk={s} hapticOk={s}", .{
                            jsonField(ev.payload_json, "shareOk"),
                            jsonField(ev.payload_json, "hapticOk"),
                        });
                        // v0.10.10：带上窗口 id 与自身 URL，多窗口隔离靠这两条断言
                        ilog("[ios] probe win={d} href={s}", .{
                            window_id, jsonField(ev.payload_json, "href"),
                        });
                        ilog("[ios] probe payload {s}", .{ev.payload_json});
                        return;
                    }
                    var arena = std.heap.ArenaAllocator.init(inst.alloc);
                    defer arena.deinit();
                    _ = ipc.dispatchEvent(config.events, context(arena.allocator(), window_id), ev.name, ev.payload_json);
                },
                .ignore => {},
            }
        }

        fn context(alloc: std.mem.Allocator, window_id: u32) ipc.Context {
            return .{
                .allocator = alloc,
                .msg_allocator = inst.alloc,
                .backend = @ptrCast(&inst),
                .window_id = window_id,
                .commands_metadata_json = bindings.commandMetadataJson(config.commands, config.events),
                .emit_fn = emitEntry,
                .quit_fn = quitEntry,
                // v0.9.3：剪贴板（UIPasteboard）与设备信息
                .clipboard_read_data_fn = clipReadData,
                .clipboard_write_data_fn = clipWriteData,
                .system_fn = systemEntry,
                .mobile_fn = mobileEntry,
                .native_plugin_fn = nativePluginEntry,
                .window_query_fn = windowQueryEntry,
                .window_fn = windowImpl,
                .spawn_window_fn = spawnWindowImpl,
                .notification_show_fn = notifShow,
                // v1.0.1-e：clearStorage（分区/全量 Web 数据删除）
                .webview_request_fn = webviewRequestImpl,
            };
        }

        fn emitEntry(_: *anyopaque, window_id: u32, message_json: []const u8) void {
            inst.deliverTo(window_id, message_json);
        }

        fn quitEntry(_: *anyopaque, code: u8) void {
            ilog("[ios] quit requested code={d}", .{code});
            std.process.exit(code);
        }

        // ------------------------------------------------------------------
        // v0.9.3：系统集成（剪贴板 / 设备信息）
        // ------------------------------------------------------------------
        fn clipReadData(_: *anyopaque, _: u32, alloc: std.mem.Allocator, format: clipboard.Format) anyerror!?clipboard.Data {
            const pb = msg0(Id, objc.cls("UIPasteboard"), "generalPasteboard");
            switch (format) {
                .text => {
                    const s = msg0(?Id, pb, "string") orelse return null;
                    return clipboard.Data{ .text = try nsToUtf8(alloc, s) };
                },
                .html => {
                    const v = msg1(?Id, pb, "valueForPasteboardType:", objc.nsStringZ("public.html")) orelse return null;
                    // UIPasteboard 通常返回 NSString；部分来源（如从网页复制）可能是 NSData。
                    const is_string = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) bool)(
                        v,
                        objc.sel("isKindOfClass:"),
                        objc.cls("NSString"),
                    );
                    var s: Id = v;
                    if (!is_string) {
                        s = objc.msgSend(*const fn (Id, Sel, Id, c_ulong) callconv(.c) Id)(
                            msg0(Id, objc.cls("NSString"), "alloc"),
                            objc.sel("initWithData:encoding:"),
                            v,
                            4, // NSUTF8StringEncoding
                        );
                        if (@intFromPtr(s) == 0) return null;
                    }
                    return clipboard.Data{ .html = try nsToUtf8(alloc, s) };
                },
                .files => {
                    const urls = msg0(?Id, pb, "URLs") orelse return null;
                    const count: c_ulong = msg0(c_ulong, urls, "count");
                    if (count == 0) return null;
                    var list: std.ArrayListUnmanaged([]const u8) = .empty;
                    defer list.deinit(alloc);
                    errdefer for (list.items) |p| alloc.free(p);
                    var i: c_ulong = 0;
                    while (i < count) : (i += 1) {
                        const url = msg1(Id, urls, "objectAtIndex:", i);
                        const p = msg0(?Id, url, "path") orelse continue;
                        const owned = try nsToUtf8(alloc, p);
                        list.append(alloc, owned) catch |e| {
                            alloc.free(owned);
                            return e;
                        };
                    }
                    if (list.items.len == 0) return null;
                    return clipboard.Data{ .files = try list.toOwnedSlice(alloc) };
                },
                // 图片是 RGBA 裸数据，UIPasteboard 只接受 UIImage/CGImage；
                // 本切片不引入 CGImage 逐像素转换，明确返回不支持。
                .image => return error.ClipboardFormatUnavailable,
            }
        }

        fn clipWriteData(_: *anyopaque, _: u32, data: clipboard.Data) anyerror!void {
            const pb = msg0(Id, objc.cls("UIPasteboard"), "generalPasteboard");
            switch (data) {
                .text => |t| {
                    _ = msg1(void, pb, "setString:", objc.nsString(t.ptr, t.len));
                },
                .html => |h| {
                    _ = objc.msgSend(*const fn (Id, Sel, Id, Id) callconv(.c) void)(
                        pb,
                        objc.sel("setValue:forPasteboardType:"),
                        objc.nsString(h.ptr, h.len),
                        objc.nsStringZ("public.html"),
                    );
                },
                .files => |files| {
                    const arr = objc.allocInit(objc.cls("NSMutableArray"));
                    for (files) |path| {
                        const url = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) Id)(
                            objc.cls("NSURL"),
                            objc.sel("fileURLWithPath:"),
                            objc.nsString(path.ptr, path.len),
                        );
                        _ = msg1(void, arr, "addObject:", url);
                    }
                    _ = msg1(void, pb, "setURLs:", arr);
                },
                .image => return error.ClipboardFormatUnavailable,
            }
        }

        // ------------------------------------------------------------------
        // v0.9.3：移动端动作（分享 / 触觉）与本地通知
        // ------------------------------------------------------------------
        const MobileArgs = struct {
            action: []const u8 = "",
            text: []const u8 = "",
            url: []const u8 = "",
            title: []const u8 = "",
            kind: []const u8 = "",
            reason: []const u8 = "",
            request_id: []const u8 = "",
            multiple: bool = false,
            mime_types: []const []const u8 = &.{},
            path: []const u8 = "",
            suggested_name: []const u8 = "",
            mime_type: []const u8 = "",
            allow_device_credential: bool = false,
            /// v0.11.0：扫码格式 / NFC 待写记录（JSON 字符串，原生侧解析）
            formats_json: []const u8 = "[]",
            records_json: []const u8 = "[]",
            /// v0.11.1：推送前台展示策略（banner | none）
            foreground: []const u8 = "banner",
            /// v0.12.2：异步消息对话框（__zilt.mobile action=dialog）
            ok_text: []const u8 = "",
            cancel_text: []const u8 = "",
            default_value: []const u8 = "",
            placeholder: []const u8 = "",
            required: bool = false,
            max_length: u32 = 0,
            trim: bool = false,
            destructive: bool = false,
        };

        fn mobileEntry(_: *anyopaque, window_id: u32, alloc: std.mem.Allocator, action: []const u8, args_json: []const u8) anyerror![]u8 {
            const parsed = std.json.parseFromSlice(MobileArgs, alloc, args_json, .{ .ignore_unknown_fields = true }) catch
                return error.InvalidArgs;
            defer parsed.deinit();
            const a = parsed.value;
            if (std.mem.eql(u8, action, "share")) return shareSheet(alloc, a.text, a.url, a.title, window_id);
            if (std.mem.eql(u8, action, "haptic")) return haptic(alloc, a.kind);
            // v0.12.2：异步消息对话框（message / confirm / ask；结果经 mobileDialog 事件回传）
            if (std.mem.eql(u8, action, "dialog")) return presentDialog(alloc, a, window_id);
            // v0.11.0：条码扫描（结果经 mobileBarcode 事件回传）
            if (std.mem.eql(u8, action, "barcode")) return startBarcode(alloc, a, window_id);
            if (std.mem.eql(u8, action, "nfcRead")) return startNfc(alloc, a, window_id, "read");
            if (std.mem.eql(u8, action, "nfcWrite")) return startNfc(alloc, a, window_id, "write");
            // v0.11.1：远程推送注册（APNs；结果经 pushNotification 事件回传）
            if (std.mem.eql(u8, action, "pushRegister")) return startPushRegister(alloc, a, window_id);
            if (std.mem.eql(u8, action, "pick")) return presentPicker(alloc, a, window_id);
            if (std.mem.eql(u8, action, "save")) return presentSave(alloc, a, window_id);
            if (std.mem.eql(u8, action, "pickFolder")) return presentPickFolder(alloc, a, window_id);
            if (std.mem.eql(u8, action, "location")) return requestLocation(alloc, a, window_id);
            if (std.mem.eql(u8, action, "biometricStatus")) return biometricStatus(alloc);
            if (std.mem.eql(u8, action, "biometric")) return authenticateBiometric(alloc, a, window_id);
            return error.UnknownMobileAction;
        }

        // ------------------------------------------------------------------
        // v0.10.7：定位（CLLocationManager 单次 requestLocation）
        // ------------------------------------------------------------------

        const Coord = extern struct { latitude: f64, longitude: f64 };

        fn locationManager() ?Id {
            if (inst.location_manager) |m| return m;
            const m = objc.allocInit(objc.cls("CLLocationManager"));
            if (@intFromPtr(m) == 0) return null;
            if (inst.location_delegate == null) {
                inst.location_delegate = objc.allocInit(objc.cls("ZiltLocationDelegate"));
            }
            _ = msg1(void, m, "setDelegate:", inst.location_delegate orelse return null);
            // kCLLocationAccuracyBest = -1.0
            _ = objc.msgSend(*const fn (Id, Sel, f64) callconv(.c) void)(m, objc.sel("setDesiredAccuracy:"), -1.0);
            inst.location_manager = m;
            return m;
        }

        fn requestLocation(alloc: std.mem.Allocator, a: MobileArgs, window_id: u32) ![]u8 {
            if (a.request_id.len == 0) return error.MissingRequestId;
            if (inst.pending_location_id != null) return error.LocationInProgress;
            const m = locationManager() orelse return error.LocationUnavailable;
            inst.pending_location_id = try inst.alloc.dupe(u8, a.request_id);
            inst.pending_location_win = window_id;

            const status: c_long = msg0(c_long, objc.cls("CLLocationManager"), "authorizationStatus");
            if (status == 0) {
                // notDetermined → 系统弹窗；授权结果走 locationManagerDidChangeAuthorization
                msg0(void, m, "requestWhenInUseAuthorization");
            } else if (status == 1 or status == 2) {
                finishLocationError("PermissionDenied");
            } else {
                msg0(void, m, "requestLocation");
            }
            return std.fmt.allocPrint(alloc, "{{\"ok\":true,\"pending\":true,\"requestId\":{f}}}", .{
                std.json.fmt(a.request_id, .{}),
            });
        }

        fn onLocationUpdate(_: Id, _: Sel, _: Id, locations: Id) callconv(.c) void {
            const n: c_ulong = msg0(c_ulong, locations, "count");
            if (n == 0) return finishLocationError("LocationUnavailable");
            const loc = msg1(Id, locations, "objectAtIndex:", n - 1);
            const c = objc.msgSend(*const fn (Id, Sel) callconv(.c) Coord)(loc, objc.sel("coordinate"));
            const alt: f64 = msg0(f64, loc, "altitude");
            const acc: f64 = msg0(f64, loc, "horizontalAccuracy");
            const speed: f64 = msg0(f64, loc, "speed");
            const course: f64 = msg0(f64, loc, "course");
            const ts_obj = msg0(Id, loc, "timestamp");
            const ts: f64 = msg0(f64, ts_obj, "timeIntervalSince1970");
            finishLocation(true, c.latitude, c.longitude, acc, alt, course, speed, ts, null);
        }

        fn onLocationFail(_: Id, _: Sel, _: Id, err: Id) callconv(.c) void {
            const code: c_long = msg0(c_long, err, "code");
            var buf: [48]u8 = undefined;
            const name = std.fmt.bufPrint(&buf, "LocationFailed({d})", .{code}) catch "LocationFailed";
            finishLocationError(name);
        }

        fn onLocationAuth(_: Id, _: Sel, _: Id) callconv(.c) void {
            if (inst.pending_location_id == null) return;
            const status: c_long = msg0(c_long, objc.cls("CLLocationManager"), "authorizationStatus");
            if (status == 3 or status == 4) {
                if (inst.location_manager) |m| msg0(void, m, "requestLocation");
            } else if (status == 1 or status == 2) {
                finishLocationError("PermissionDenied");
            }
        }

        fn finishLocationError(name: []const u8) void {
            finishLocation(false, 0, 0, 0, 0, 0, 0, 0, name);
        }

        fn finishLocation(ok: bool, lat: f64, lon: f64, acc: f64, alt: f64, heading: f64, speed: f64, ts: f64, err: ?[]const u8) void {
            const rid = inst.pending_location_id orelse return;
            inst.pending_location_id = null;
            defer inst.alloc.free(rid);
            const payload = if (ok)
                std.fmt.allocPrint(
                    inst.alloc,
                    "{{\"ok\":true,\"requestId\":{f},\"latitude\":{d},\"longitude\":{d},\"accuracy\":{d},\"altitude\":{d},\"heading\":{d},\"speed\":{d},\"timestamp\":{d}}}",
                    .{ std.json.fmt(rid, .{}), lat, lon, acc, alt, heading, speed, ts },
                ) catch return
            else
                std.fmt.allocPrint(
                    inst.alloc,
                    "{{\"ok\":false,\"requestId\":{f},\"error\":{f}}}",
                    .{ std.json.fmt(rid, .{}), std.json.fmt(err orelse "LocationFailed", .{}) },
                ) catch return;
            defer inst.alloc.free(payload);
            emitEventTo(inst.pending_location_win, "mobileLocation", payload);
            ilog("[ios] location ok={s} lat={d} lon={d} err={s}", .{
                boolStr(ok), lat, lon, err orelse "",
            });
        }

        // ------------------------------------------------------------------
        // v0.10.7：生物识别（LAContext；reply 用全局 block，无捕获）
        // ------------------------------------------------------------------

        const BlockDescriptor = extern struct { reserved: c_ulong, size: c_ulong };
        const ReplyBlock = extern struct {
            isa: ?*anyopaque,
            flags: c_int,
            reserved: c_int,
            invoke: *const fn (?*anyopaque, i8, ?Id) callconv(.c) void,
            descriptor: *const BlockDescriptor,
        };
        extern var _NSConcreteGlobalBlock: ?*anyopaque;
        const block_descriptor = BlockDescriptor{ .reserved = 0, .size = @sizeOf(ReplyBlock) };
        var biometric_block = ReplyBlock{
            .isa = null,
            .flags = 1 << 28, // BLOCK_IS_GLOBAL（无捕获，永不 copy/dispose）
            .reserved = 0,
            .invoke = &onBiometricReply,
            .descriptor = &block_descriptor,
        };

        fn biometricStatus(alloc: std.mem.Allocator) ![]u8 {
            const ctx = objc.allocInit(objc.cls("LAContext"));
            var err: ?Id = null;
            const ok = objc.msgSend(*const fn (Id, Sel, c_long, *?Id) callconv(.c) bool)(
                ctx,
                objc.sel("canEvaluatePolicy:error:"),
                1,
                &err,
            );
            var dc_err: ?Id = null;
            const device_credential = objc.msgSend(*const fn (Id, Sel, c_long, *?Id) callconv(.c) bool)(
                ctx,
                objc.sel("canEvaluatePolicy:error:"),
                2,
                &dc_err,
            );
            const bt: c_long = msg0(c_long, ctx, "biometryType");
            const kind = switch (bt) {
                1 => "touch",
                2 => "face",
                else => "none",
            };
            ilog("[ios] biometric status ok={s} type={s} deviceCredential={s}", .{
                boolStr(ok), kind, boolStr(device_credential),
            });
            return std.fmt.allocPrint(alloc, "{{\"available\":{s},\"type\":\"{s}\",\"deviceCredential\":{s}}}", .{
                if (ok) "true" else "false", kind, if (device_credential) "true" else "false",
            });
        }

        fn authenticateBiometric(alloc: std.mem.Allocator, a: MobileArgs, window_id: u32) ![]u8 {
            if (a.request_id.len == 0) return error.MissingRequestId;
            if (inst.pending_biometric_id != null) return error.BiometricInProgress;
            inst.pending_biometric_id = try inst.alloc.dupe(u8, a.request_id);
            inst.pending_biometric_win = window_id;
            const ctx = objc.allocInit(objc.cls("LAContext"));
            // LAPolicyDeviceOwnerAuthenticationWithBiometrics = 1
            // LAPolicyDeviceOwnerAuthentication = 2（生物特征 + 设备密码/图案）
            const policy: c_long = if (a.allow_device_credential) 2 else 1;
            var err: ?Id = null;
            const can = objc.msgSend(*const fn (Id, Sel, c_long, *?Id) callconv(.c) bool)(
                ctx,
                objc.sel("canEvaluatePolicy:error:"),
                policy,
                &err,
            );
            if (!can) {
                finishBiometric(false, err);
                return std.fmt.allocPrint(alloc, "{{\"ok\":false,\"requestId\":{f}}}", .{
                    std.json.fmt(a.request_id, .{}),
                });
            }
            const reason = if (a.reason.len == 0) "请验证身份" else a.reason;
            const rz = inst.alloc.allocSentinel(u8, reason.len, 0) catch return error.OutOfMemory;
            defer inst.alloc.free(rz);
            @memcpy(rz[0..reason.len], reason);
            ilog("[ios] biometric evaluate reason={s} policy={d}", .{ reason, policy });
            _ = objc.msgSend(*const fn (Id, Sel, c_long, Id, *const ReplyBlock) callconv(.c) void)(
                ctx,
                objc.sel("evaluatePolicy:localizedReason:reply:"),
                policy,
                objc.nsStringZ(rz.ptr),
                &biometric_block,
            );
            return std.fmt.allocPrint(alloc, "{{\"ok\":true,\"pending\":true,\"requestId\":{f}}}", .{
                std.json.fmt(a.request_id, .{}),
            });
        }

        fn onBiometricReply(_: ?*anyopaque, success: i8, err: ?Id) callconv(.c) void {
            finishBiometric(success != 0, err);
        }

        fn finishBiometric(ok: bool, err: ?Id) void {
            const rid = inst.pending_biometric_id orelse return;
            inst.pending_biometric_id = null;
            defer inst.alloc.free(rid);
            if (ok) {
                const payload = std.fmt.allocPrint(inst.alloc, "{{\"ok\":true,\"requestId\":{f}}}", .{std.json.fmt(rid, .{})}) catch return;
                defer inst.alloc.free(payload);
                emitEventTo(inst.pending_biometric_win, "mobileBiometric", payload);
                ilog("[ios] biometric ok=true id={s}", .{rid});
                return;
            }
            const code: c_long = if (err) |e| msg0(c_long, e, "code") else 0;
            const name = switch (code) {
                -2 => "UserCancel",
                -3 => "UserFallback",
                -4 => "SystemCancel",
                -5 => "PasscodeNotSet",
                -6 => "BiometryNotAvailable",
                -7 => "BiometryNotEnrolled",
                -8 => "BiometryLockout",
                -9 => "AppCancel",
                -10 => "InvalidContext",
                else => "BiometricFailed",
            };
            const payload = std.fmt.allocPrint(inst.alloc, "{{\"ok\":false,\"requestId\":{f},\"error\":\"{s}\",\"code\":{d}}}", .{ std.json.fmt(rid, .{}), name, code }) catch return;
            defer inst.alloc.free(payload);
            emitEventTo(inst.pending_biometric_win, "mobileBiometric", payload);
            ilog("[ios] biometric ok=false error={s} code={d}", .{ name, code });
        }

        // ------------------------------------------------------------------
        // v0.12.2：异步消息对话框（UIAlertController；不桥接同步 dialog_fn）
        // ------------------------------------------------------------------
        const DialogActionBlock = extern struct {
            isa: ?*anyopaque,
            flags: c_int,
            reserved: c_int,
            invoke: *const fn (?*anyopaque, ?Id) callconv(.c) void,
            descriptor: *const BlockDescriptor,
        };
        const dialog_block_descriptor = BlockDescriptor{ .reserved = 0, .size = @sizeOf(DialogActionBlock) };
        var dialog_ok_block = DialogActionBlock{
            .isa = null,
            .flags = 1 << 28,
            .reserved = 0,
            .invoke = &onDialogOkBlock,
            .descriptor = &dialog_block_descriptor,
        };
        var dialog_cancel_block = DialogActionBlock{
            .isa = null,
            .flags = 1 << 28,
            .reserved = 0,
            .invoke = &onDialogCancelBlock,
            .descriptor = &dialog_block_descriptor,
        };

        fn onDialogOkBlock(_: ?*anyopaque, _: ?Id) callconv(.c) void {
            dialogConfirm();
        }

        fn onDialogCancelBlock(_: ?*anyopaque, _: ?Id) callconv(.c) void {
            dialogCancel();
        }

        fn dialogAction(title: []const u8, style: c_long, block: *const DialogActionBlock) Id {
            return objc.msgSend(*const fn (Id, Sel, Id, c_long, ?*const anyopaque) callconv(.c) Id)(
                objc.cls("UIAlertAction"),
                objc.sel("actionWithTitle:style:handler:"),
                objc.nsString(title.ptr, title.len),
                style,
                @ptrCast(block),
            );
        }

        fn presentDialog(alloc: std.mem.Allocator, a: MobileArgs, window_id: u32) ![]u8 {
            if (a.request_id.len == 0) return error.MissingRequestId;
            const action = mobile_dialog.parseAction(a.kind) orelse return error.InvalidDialogArgs;
            const req = mobile_dialog.Request{
                .action = action,
                .text = a.text,
                .title = a.title,
                .ok_text = a.ok_text,
                .cancel_text = a.cancel_text,
                .default_value = a.default_value,
                .placeholder = a.placeholder,
                .required = a.required,
                .max_length = a.max_length,
                .trim = a.trim,
                .destructive = a.destructive,
            };
            mobile_dialog.validate(req) catch return error.InvalidDialogArgs;
            if (inst.pending_dialog != null) return error.DialogInProgress;
            const root = inst.vcForWindow(window_id) orelse return error.NoDialogHost;
            if (msg0(?Id, root, "presentedViewController") != null) {
                // v0.12.2：finishDialog 先清 pending_dialog 再异步 dismiss；紧邻的下一个对话框可能
                // 在 UIKit 释放 presentedViewController 前到达（模拟器实测 a3 偶发撞 450ms 窗口）。
                // 仅当框架自身无 pending 对话框时做有界 runloop 排空（最多 1.5s，释放即刻返回）；
                // 仍有模态占用则维持 fail-closed `DialogInProgress`。
                const loop = msg0(Id, objc.cls("NSRunLoop"), "currentRunLoop");
                var tries: u8 = 0;
                while (tries < 30) : (tries += 1) {
                    if (msg0(?Id, root, "presentedViewController") == null) break;
                    const date = objc.msgSend(*const fn (Id, Sel, f64) callconv(.c) Id)(
                        objc.cls("NSDate"), objc.sel("dateWithTimeIntervalSinceNow:"), 0.05,
                    );
                    _ = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) void)(
                        loop, objc.sel("runUntilDate:"), date,
                    );
                }
            }
            if (msg0(?Id, root, "presentedViewController") != null) return error.DialogInProgress;
            // 响应串先于状态登记分配：后续任何失败都不会留下悬空 pending。
            const resp = try std.fmt.allocPrint(alloc, "{{\"ok\":true,\"pending\":true,\"requestId\":{f}}}", .{
                std.json.fmt(a.request_id, .{}),
            });

            const ok_label = if (a.ok_text.len > 0) a.ok_text else "OK";
            const cancel_label = if (a.cancel_text.len > 0) a.cancel_text else "Cancel";
            const title_id: ?Id = if (a.title.len > 0) objc.nsString(a.title.ptr, a.title.len) else null;
            const text_id: ?Id = if (a.text.len > 0) objc.nsString(a.text.ptr, a.text.len) else null;
            const alert = objc.msgSend(*const fn (Id, Sel, ?Id, ?Id, c_long) callconv(.c) Id)(
                objc.cls("UIAlertController"),
                objc.sel("alertControllerWithTitle:message:preferredStyle:"),
                title_id,
                text_id,
                1, // UIAlertControllerStyleAlert
            );
            if (@intFromPtr(alert) == 0) return error.NoDialogHost;

            if (action == .ask) {
                _ = objc.msgSend(*const fn (Id, Sel, ?*anyopaque) callconv(.c) void)(
                    alert,
                    objc.sel("addTextFieldWithConfigurationHandler:"),
                    null,
                );
                const fields = msg0(Id, alert, "textFields");
                const tf = msg1(Id, fields, "objectAtIndex:", @as(c_ulong, 0));
                if (a.placeholder.len > 0) {
                    _ = msg1(void, tf, "setPlaceholder:", objc.nsString(a.placeholder.ptr, a.placeholder.len));
                }
                if (a.default_value.len > 0) {
                    _ = msg1(void, tf, "setText:", objc.nsString(a.default_value.ptr, a.default_value.len));
                }
                if (inst.dialog_target == null) {
                    inst.dialog_target = objc.allocInit(objc.cls("ZiltDialogTextTarget"));
                }
                _ = objc.msgSend(*const fn (Id, Sel, Id, Sel, c_ulong) callconv(.c) void)(
                    tf,
                    objc.sel("addTarget:action:forControlEvents:"),
                    inst.dialog_target.?,
                    objc.sel("textChanged:"),
                    @as(c_ulong, 1 << 17), // UIControlEventEditingChanged
                );
            }

            const ok_style: c_long = if (a.destructive and action != .message) 2 else 0;
            const ok_action = dialogAction(ok_label, ok_style, &dialog_ok_block);
            if (@intFromPtr(ok_action) == 0) return error.NoDialogHost;
            _ = msg1(void, alert, "addAction:", ok_action);
            if (action != .message) {
                const cancel_action = dialogAction(cancel_label, 1, &dialog_cancel_block);
                if (@intFromPtr(cancel_action) != 0) _ = msg1(void, alert, "addAction:", cancel_action);
            }
            if (action == .ask) {
                const acceptable = mobile_dialog.isAskAcceptable(a.default_value, .{
                    .required = a.required,
                    .max_length = a.max_length,
                    .trim = a.trim,
                });
                _ = msg1(void, ok_action, "setEnabled:", acceptable);
            }

            const rid = try inst.alloc.dupe(u8, a.request_id);
            inst.dialog_seq += 1;
            inst.pending_dialog = .{
                .request_id = rid,
                .action = action,
                .window_id = window_id,
                .root = root,
                .alert = alert,
                .ok_action = ok_action,
                .required = a.required,
                .trim = a.trim,
                .max_length = a.max_length,
                .auto_index = inst.dialog_seq - 1,
            };
            _ = objc.msgSend(*const fn (Id, Sel, Id, bool, ?Id) callconv(.c) void)(
                root,
                objc.sel("presentViewController:animated:completion:"),
                alert,
                true,
                @as(?Id, null),
            );
            ilog("[ios] dialog presented kind={s} id={s}", .{ action.name(), a.request_id });
            if (dialogAutoToken(inst.dialog_seq - 1) != null) {
                if (inst.dialog_target == null) inst.dialog_target = objc.allocInit(objc.cls("ZiltDialogTextTarget"));
                _ = objc.msgSend(*const fn (Id, Sel, Sel, ?Id, f64) callconv(.c) void)(
                    inst.dialog_target.?,
                    objc.sel("performSelector:withObject:afterDelay:"),
                    objc.sel("autoStep:"),
                    @as(?Id, null),
                    @as(f64, 0.35),
                );
            }
            return resp;
        }

        fn dialogTextField() ?Id {
            const p = inst.pending_dialog orelse return null;
            if (p.action != .ask) return null;
            const fields = msg0(Id, p.alert, "textFields");
            const n: c_ulong = msg0(c_ulong, fields, "count");
            if (n == 0) return null;
            return msg1(Id, fields, "objectAtIndex:", @as(c_ulong, 0));
        }

        fn dialogTextFieldText() ?[]u8 {
            const tf = dialogTextField() orelse return null;
            const ns_text = msg0(?Id, tf, "text") orelse return null;
            return nsToUtf8(inst.alloc, ns_text) catch null;
        }

        fn onDialogTextChanged(_: Id, _: Sel, _: Id) callconv(.c) void {
            const p = inst.pending_dialog orelse return;
            if (p.action != .ask) return;
            const tf = dialogTextField() orelse return;
            const ns_text = msg0(?Id, tf, "text") orelse return;
            const raw = nsToUtf8(inst.alloc, ns_text) catch return;
            defer inst.alloc.free(raw);
            var checked: []const u8 = raw;
            var truncated: ?[]u8 = null;
            defer if (truncated) |t| inst.alloc.free(t);
            if (p.max_length > 0 and mobile_dialog.utf16Len(raw) > p.max_length) {
                const sub = msg1(Id, ns_text, "substringToIndex:", @as(c_ulong, p.max_length));
                _ = msg1(void, tf, "setText:", sub);
                truncated = nsToUtf8(inst.alloc, sub) catch null;
                if (truncated) |t| checked = t;
            }
            const enabled = mobile_dialog.isAskAcceptable(checked, .{
                .required = p.required,
                .max_length = p.max_length,
                .trim = p.trim,
            });
            if (p.ok_action) |act| _ = msg1(void, act, "setEnabled:", enabled);
        }

        fn dialogConfirm() void {
            const p = inst.pending_dialog orelse return;
            var owned: ?[]u8 = null;
            defer if (owned) |t| inst.alloc.free(t);
            var raw: []const u8 = "";
            if (p.action == .ask) {
                if (dialogTextFieldText()) |t| {
                    owned = t;
                    raw = t;
                }
            }
            finishDialog(true, false, raw);
        }

        fn dialogCancel() void {
            finishDialog(false, true, "");
        }

        fn finishDialog(confirmed: bool, cancelled: bool, raw_value: []const u8) void {
            const p = inst.pending_dialog orelse return;
            inst.pending_dialog = null;
            defer inst.alloc.free(p.request_id);

            var owned_value: ?[]u8 = null;
            defer if (owned_value) |v| inst.alloc.free(v);
            var value: []const u8 = "";
            var err_name: ?[]const u8 = null;
            if (p.action == .ask and confirmed) {
                const opts = mobile_dialog.AskOptions{
                    .required = p.required,
                    .max_length = p.max_length,
                    .trim = p.trim,
                };
                if (mobile_dialog.normalizeAskValue(inst.alloc, raw_value, opts)) |v| {
                    owned_value = v;
                    value = v;
                } else |err| {
                    err_name = switch (err) {
                        error.InputRequired => "InputRequired",
                        error.InputTooLong => "InputTooLong",
                        else => "DialogFailed",
                    };
                }
            }
            const ok = err_name == null;
            const eff_confirmed = ok and confirmed;
            const eff_cancelled = ok and cancelled;
            const payload = mobile_dialog.resultPayload(
                inst.alloc,
                p.request_id,
                p.action,
                ok,
                eff_confirmed,
                eff_cancelled,
                value,
                err_name,
            ) catch return;
            defer inst.alloc.free(payload);
            ilog("[ios] dialog done kind={s} ok={s} confirmed={s} cancelled={s} err={s} value={s}", .{
                p.action.name(),
                boolStr(ok),
                boolStr(eff_confirmed),
                boolStr(eff_cancelled),
                err_name orelse "",
                value,
            });
            emitEventTo(p.window_id, "mobileDialog", payload);
        }

        fn dialogAutoEnv() ?[]const u8 {
            const raw = getenv("ZILT_DIALOG_AUTO") orelse return null;
            const s = std.mem.span(raw);
            if (s.len == 0) return null;
            return s;
        }

        fn dialogAutoToken(index: usize) ?[]const u8 {
            const script = dialogAutoEnv() orelse return null;
            var it = std.mem.splitScalar(u8, script, ',');
            var i: usize = 0;
            while (it.next()) |tok| : (i += 1) {
                if (i == index) return tok;
            }
            return null;
        }

        fn onDialogAutoStep(_: Id, _: Sel, _: Id) callconv(.c) void {
            const p = inst.pending_dialog orelse return;
            const token = dialogAutoToken(p.auto_index) orelse return;
            ilog("[ios] dialog auto kind={s} token={s}", .{ p.action.name(), token });
            const is_ok = !std.mem.eql(u8, token, "cancel");
            if (p.action == .ask and is_ok and std.mem.startsWith(u8, token, "ok:")) {
                const text = token[3..];
                if (dialogTextField()) |tf| {
                    _ = msg1(void, tf, "setText:", objc.nsString(text.ptr, text.len));
                }
            }
            // 自动路径不经过系统按钮自动 dismiss；先无动画关闭再走同一完成回调。
            _ = objc.msgSend(*const fn (Id, Sel, bool, ?Id) callconv(.c) void)(
                p.root,
                objc.sel("dismissViewControllerAnimated:completion:"),
                false,
                @as(?Id, null),
            );
            if (is_ok) {
                dialogConfirm();
            } else {
                dialogCancel();
            }
        }

        // ------------------------------------------------------------------
        // v0.10.3：文档/照片选择（UIDocumentPicker / UIImagePicker）
        // ------------------------------------------------------------------
        // ------------------------------------------------------------------
        // v0.11.0：NFC NDEF 读 / 写（CoreNFC → mobileNfc 事件）
        // ------------------------------------------------------------------

        const NfcBlock = extern struct {
            isa: ?*anyopaque,
            flags: c_int,
            reserved: c_int,
            invoke: *const fn (?*anyopaque, ?Id) callconv(.c) void,
            descriptor: *const BlockDescriptor,
        };
        var nfc_block = NfcBlock{
            .isa = null,
            .flags = 1 << 28,
            .reserved = 0,
            .invoke = &onNfcBlock,
            .descriptor = &block_descriptor,
        };

        fn startNfc(alloc: std.mem.Allocator, a: MobileArgs, window_id: u32, mode: []const u8) ![]u8 {
            if (a.request_id.len == 0) return error.MissingRequestId;
            if (inst.nfc_session != null) return error.NfcInProgress;
            const reading = objc.msgSend(*const fn (Id, Sel) callconv(.c) bool)(
                objc.cls("NFCNDEFReaderSession"), objc.sel("readingAvailable"),
            );
            if (!reading) return error.NfcUnavailable;

            inst.nfc_win = window_id;
            inst.nfc_write = std.mem.eql(u8, mode, "write");
            inst.nfc_stage = 0;
            inst.nfc_request = try inst.alloc.dupe(u8, a.request_id);
            if (inst.nfc_write) {
                inst.nfc_write_json = try inst.alloc.dupe(u8, a.records_json);
            }

            const del = objc.allocInit(objc.cls("ZiltNfcDelegate"));
            inst.nfc_delegate = del;
            const queue = dispatch_queue_create("app.zilt.nfc", null);
            if (queue) |q| inst.nfc_queue = q;
            const session = objc.msgSend(*const fn (Id, Sel, Id, ?*anyopaque, bool) callconv(.c) Id)(
                msg0(Id, objc.cls("NFCNDEFReaderSession"), "alloc"),
                objc.sel("initWithDelegate:queue:invalidateAfterFirstRead:"),
                del,
                inst.nfc_queue,
                !inst.nfc_write,
            );
            if (@intFromPtr(session) == 0) {
                freeNfcState();
                return error.NfcUnavailable;
            }
            inst.nfc_session = session;
            _ = msg1(void, session, "setAlertMessage:", objc.nsStringZ(if (inst.nfc_write) "贴近 NFC 标签写入" else "扫描 NFC 标签"));
            _ = msg0(void, session, "begin");
            ilog("[ios] nfc begin mode={s} id={s}", .{ mode, a.request_id });
            return std.fmt.allocPrint(alloc, "{{\"ok\":true,\"pending\":true,\"requestId\":{f}}}", .{
                std.json.fmt(a.request_id, .{}),
            });
        }

        fn onNfcDetected(_: Id, _: Sel, _: Id, messages: Id) callconv(.c) void {
            const count: c_ulong = msg0(c_ulong, messages, "count");
            if (count == 0) {
                finishNfcErr("NfcEmptyMessage");
                return;
            }
            const msg = msg1(Id, messages, "objectAtIndex:", @as(c_ulong, 0));
            const records = nfcRecordsJson(inst.alloc, msg) catch {
                finishNfcErr("NfcFailed");
                return;
            };
            defer inst.alloc.free(records);
            finishNfcOk(records);
        }

        fn onNfcInvalidated(_: Id, _: Sel, _: Id, err: Id) callconv(.c) void {
            // 我们主动 invalidate（成功后）时 request 已清空，这里直接忽略
            if (inst.nfc_request == null) return;
            if (@intFromPtr(err) == 0) return;
            const desc = msg0(?Id, err, "localizedDescription");
            const d = if (desc) |id| (nsToUtf8(inst.alloc, id) catch "NfcFailed") else "NfcCancelled";
            defer if (desc != null) inst.alloc.free(d);
            // 用户取消：NFCReaderErrorSessionInvalidated / 200
            finishNfcErr(d);
        }

        fn onNfcTags(_: Id, _: Sel, _: Id, tags: Id) callconv(.c) void {
            if (inst.nfc_session == null) return;
            const count: c_ulong = msg0(c_ulong, tags, "count");
            if (count == 0) {
                finishNfcErr("NfcNoTag");
                return;
            }
            const tag = msg1(Id, tags, "objectAtIndex:", @as(c_ulong, 0));
            inst.nfc_stage = 0;
            const session = inst.nfc_session orelse return;
            _ = objc.msgSend(*const fn (Id, Sel, Id, ?Id) callconv(.c) void)(
                session, objc.sel("connectToTag:completionHandler:"), tag, @as(?Id, @ptrCast(&nfc_block)),
            );
        }

        /// connectToTag / writeNDEF 的 completionHandler（全局 block，无捕获，状态走 inst）
        fn onNfcBlock(_: ?*anyopaque, err: ?Id) callconv(.c) void {
            if (inst.nfc_session == null) return;
            const has_err = err != null and @intFromPtr(err.?) != 0;
            if (inst.nfc_stage == 0) {
                if (has_err) {
                    finishNfcErr("NfcConnectFailed");
                    return;
                }
                const payloads = buildNfcPayloads(inst.alloc, inst.nfc_write_json orelse "[]") catch {
                    finishNfcErr("NfcInvalidRecords");
                    return;
                };
                const msg = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) Id)(
                    objc.cls("NFCNDEFMessage"), objc.sel("ndefMessageWithPayloads:"), payloads,
                );
                inst.nfc_stage = 1;
                _ = objc.msgSend(*const fn (Id, Sel, Id, ?Id) callconv(.c) void)(
                    inst.nfc_session.?, objc.sel("writeNDEF:completionHandler:"), msg, @as(?Id, @ptrCast(&nfc_block)),
                );
                return;
            }
            if (has_err) {
                finishNfcErr("NfcWriteFailed");
            } else {
                finishNfcOk("[]");
            }
        }

        fn nfcRecordsJson(alloc: std.mem.Allocator, msg: Id) ![]u8 {
            const records = msg0(?Id, msg, "records") orelse return try alloc.dupe(u8, "[]");
            const n: c_ulong = msg0(c_ulong, records, "count");
            var out: std.ArrayListUnmanaged(u8) = .empty;
            errdefer out.deinit(alloc);
            try out.appendSlice(alloc, "[");
            var i: c_ulong = 0;
            while (i < n) : (i += 1) {
                const r = msg1(Id, records, "objectAtIndex:", i);
                const tnf: c_long = msg0(c_long, r, "typeNameFormat");
                const t = dataToUtf8(alloc, msg0(?Id, r, "type")) catch "";
                defer if (t.len > 0) alloc.free(t);
                const idb = dataToUtf8(alloc, msg0(?Id, r, "identifier")) catch "";
                defer if (idb.len > 0) alloc.free(idb);
                const p = dataToUtf8(alloc, msg0(?Id, r, "payload")) catch "";
                defer if (p.len > 0) alloc.free(p);
                if (i != 0) try out.append(alloc, ',');
                try out.appendSlice(alloc, try std.fmt.allocPrint(alloc,
                    "{{\"tnf\":{d},\"type\":{f},\"id\":{f},\"payload\":{f}}}",
                    .{ tnf, std.json.fmt(t, .{}), std.json.fmt(idb, .{}), std.json.fmt(p, .{}) }));
            }
            try out.appendSlice(alloc, "]");
            return out.toOwnedSlice(alloc);
        }

        /// 用户传入 [{text} | {uri}] → NSArray<NFCNDEFPayload>
        fn buildNfcPayloads(alloc: std.mem.Allocator, json: []const u8) !Id {
            const Rec = struct { text: ?[]const u8 = null, uri: ?[]const u8 = null };
            const parsed = std.json.parseFromSlice([]Rec, alloc, json, .{ .ignore_unknown_fields = true }) catch
                return error.InvalidArgs;
            defer parsed.deinit();
            const arr = objc.allocInit(objc.cls("NSMutableArray"));
            for (parsed.value) |rec| {
                var payload: ?Id = null;
                if (rec.uri) |u| {
                    if (u.len > 0) payload = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) ?Id)(
                        objc.cls("NFCNDEFPayload"), objc.sel("wellKnownTypeURIPayloadWithString:"), objc.nsString(u.ptr, u.len),
                    );
                } else if (rec.text) |t| {
                    payload = objc.msgSend(*const fn (Id, Sel, Id, ?Id) callconv(.c) ?Id)(
                        objc.cls("NFCNDEFPayload"),
                        objc.sel("wellKnownTypeTextPayloadWithString:locale:"),
                        objc.nsString(t.ptr, t.len),
                        @as(?Id, null),
                    );
                }
                if (payload) |p| _ = msg1(void, arr, "addObject:", p);
            }
            return arr;
        }

        fn dataToUtf8(alloc: std.mem.Allocator, data: ?Id) ![]u8 {
            const d = data orelse return alloc.dupe(u8, "");
            const len: c_ulong = msg0(c_ulong, d, "length");
            if (len == 0) return alloc.dupe(u8, "");
            const bytes = msg0(?[*]const u8, d, "bytes") orelse return alloc.dupe(u8, "");
            return alloc.dupe(u8, bytes[0..@intCast(len)]);
        }

        fn finishNfcOk(records_json: []const u8) void {
            const rid = inst.nfc_request orelse return;
            const payload = std.fmt.allocPrint(inst.alloc,
                "{{\"requestId\":{f},\"ok\":true,\"records\":{s}}}",
                .{ std.json.fmt(rid, .{}), records_json }) catch return;
            defer inst.alloc.free(payload);
            ilog("[ios] nfc ok records={s}", .{records_json});
            emitEventTo(inst.nfc_win, "mobileNfc", payload);
            invalidateNfcSession();
            freeNfcState();
        }

        fn finishNfcErr(name: []const u8) void {
            const rid = inst.nfc_request orelse return;
            const payload = std.fmt.allocPrint(inst.alloc,
                "{{\"requestId\":{f},\"ok\":false,\"error\":{f}}}",
                .{ std.json.fmt(rid, .{}), std.json.fmt(name, .{}) }) catch return;
            defer inst.alloc.free(payload);
            ilog("[ios] nfc error {s}", .{name});
            emitEventTo(inst.nfc_win, "mobileNfc", payload);
            invalidateNfcSession();
            freeNfcState();
        }

        fn invalidateNfcSession() void {
            if (inst.nfc_session) |sess| _ = msg0(void, sess, "invalidate");
        }

        fn freeNfcState() void {
            if (inst.nfc_request) |old| inst.alloc.free(old);
            inst.nfc_request = null;
            if (inst.nfc_write_json) |old| inst.alloc.free(old);
            inst.nfc_write_json = null;
            inst.nfc_session = null;
            inst.nfc_delegate = null;
            inst.nfc_stage = 0;
        }

        // ------------------------------------------------------------------
        // v0.11.1：远程推送（APNs：权限 → registerForRemoteNotifications → token）
        // ------------------------------------------------------------------

        const PushAuthBlock = extern struct {
            isa: ?*anyopaque,
            flags: c_int,
            reserved: c_int,
            invoke: *const fn (?*anyopaque, i8, ?Id) callconv(.c) void,
            descriptor: *const BlockDescriptor,
        };
        var push_auth_block = PushAuthBlock{
            .isa = null,
            .flags = 1 << 28,
            .reserved = 0,
            .invoke = &onPushAuthReply,
            .descriptor = &block_descriptor,
        };

        const PushPresentBlock = extern struct {
            isa: ?*anyopaque,
            flags: c_int,
            reserved: c_int,
            invoke: ?*const fn (?*anyopaque, c_ulong) callconv(.c) void,
            descriptor: *const BlockDescriptor,
        };

        fn ensurePushCenterDelegate() void {
            const center = msg0(Id, objc.cls("UNUserNotificationCenter"), "currentNotificationCenter");
            if (inst.push_center_delegate == null) {
                const d = objc.allocInit(objc.cls("ZiltNotificationCenterDelegate"));
                if (@intFromPtr(d) == 0) return;
                inst.push_center_delegate = d;
            }
            if (!inst.push_center_ready) {
                _ = msg1(void, center, "setDelegate:", inst.push_center_delegate);
                inst.push_center_ready = true;
            }
        }

        fn startPushRegister(alloc: std.mem.Allocator, a: MobileArgs, window_id: u32) ![]u8 {
            if (a.request_id.len == 0) return error.MissingRequestId;
            if (inst.push_request != null) return error.PushInProgress;
            ensurePushCenterDelegate();
            inst.push_request = try inst.alloc.dupe(u8, a.request_id);
            inst.push_win = window_id;
            inst.push_foreground = if (std.mem.eql(u8, a.foreground, "none")) "none" else "banner";
            inst.push_permission = "unknown";
            ilog("[ios] push register begin id={s} foreground={s}", .{ a.request_id, inst.push_foreground });
            const center = msg0(Id, objc.cls("UNUserNotificationCenter"), "currentNotificationCenter");
            // UNAuthorizationOptionBadge|Sound|Alert|Provisional = 1|2|4|8
            _ = objc.msgSend(*const fn (Id, Sel, c_ulong, *const PushAuthBlock) callconv(.c) void)(
                center,
                objc.sel("requestAuthorizationWithOptions:completionHandler:"),
                1 | 2 | 4 | 8,
                &push_auth_block,
            );
            return std.fmt.allocPrint(alloc, "{{\"ok\":true,\"pending\":true,\"requestId\":{f}}}", .{
                std.json.fmt(a.request_id, .{}),
            });
        }

        fn onPushAuthReply(_: ?*anyopaque, granted: i8, _: ?Id) callconv(.c) void {
            if (inst.push_request == null) return;
            if (granted != 0) {
                inst.push_permission = "granted";
                const app = msg0(Id, objc.cls("UIApplication"), "sharedApplication");
                _ = msg0(void, app, "registerForRemoteNotifications");
                ilog("[ios] push auth granted -> registerForRemoteNotifications", .{});
            } else {
                inst.push_permission = "denied";
                finishPushRegister(false, null, "PushPermissionDenied");
            }
        }

        fn onDidRegisterPush(_: Id, _: Sel, _: Id, device_token: Id) callconv(.c) void {
            const len: c_ulong = msg0(c_ulong, device_token, "length");
            const bytes = msg0(?[*]const u8, device_token, "bytes");
            if (len == 0 or len > 128 or bytes == null) {
                finishPushRegister(false, null, "PushTokenUnavailable");
                return;
            }
            var token: [256]u8 = undefined;
            const hex = "0123456789abcdef";
            const n: usize = @intCast(len);
            for (bytes.?[0..n], 0..) |b, i| {
                token[i * 2] = hex[b >> 4];
                token[i * 2 + 1] = hex[b & 0xf];
            }
            finishPushRegister(true, token[0 .. n * 2], null);
        }

        fn onDidFailPush(_: Id, _: Sel, _: Id, err: ?Id) callconv(.c) void {
            const code: c_long = if (err) |e| msg0(c_long, e, "code") else 0;
            ilog("[ios] push register failed code={d}", .{code});
            finishPushRegister(false, null, "PushNotRegistered");
        }

        fn finishPushRegister(ok: bool, token: ?[]const u8, err: ?[]const u8) void {
            const rid = inst.push_request orelse return;
            inst.push_request = null;
            defer inst.alloc.free(rid);
            const payload = if (ok)
                std.fmt.allocPrint(
                    inst.alloc,
                    "{{\"kind\":\"registration\",\"ok\":true,\"requestId\":{f},\"platform\":\"ios\",\"permission\":\"{s}\",\"token\":\"{s}\"}}",
                    .{ std.json.fmt(rid, .{}), inst.push_permission, token orelse "" },
                ) catch return
            else
                std.fmt.allocPrint(
                    inst.alloc,
                    "{{\"kind\":\"registration\",\"ok\":false,\"requestId\":{f},\"platform\":\"ios\",\"permission\":\"{s}\",\"error\":\"{s}\"}}",
                    .{ std.json.fmt(rid, .{}), inst.push_permission, err orelse "PushRegistrationFailed" },
                ) catch return;
            defer inst.alloc.free(payload);
            emitEventTo(inst.push_win, "pushNotification", payload);
            ilog("[ios] push register ok={s} id={s} error={s}", .{ boolStr(ok), rid, err orelse "" });
        }

        const PushMsgPayload = struct { kind: []const u8, platform: []const u8, title: []const u8, body: []const u8 };

        fn onPushWillPresent(_: Id, _: Sel, _: Id, note: Id, completion: ?Id) callconv(.c) void {
            // 前台展示策略：banner（默认）→ Banner|List|Sound|Badge；none → 0（只发事件）
            const opts: c_ulong = if (std.mem.eql(u8, inst.push_foreground, "none")) 0 else (1 | 2 | 8 | 16);
            var title_owned: ?[]u8 = null;
            defer if (title_owned) |s| inst.alloc.free(s);
            var body_owned: ?[]u8 = null;
            defer if (body_owned) |s| inst.alloc.free(s);
            if (msg0(?Id, note, "request")) |req| {
                if (msg0(?Id, req, "content")) |content| {
                    if (msg0(?Id, content, "title")) |t| title_owned = nsToUtf8(inst.alloc, t) catch null;
                    if (msg0(?Id, content, "body")) |b| body_owned = nsToUtf8(inst.alloc, b) catch null;
                }
            }
            if (std.json.Stringify.valueAlloc(inst.alloc, PushMsgPayload{
                .kind = "message",
                .platform = "ios",
                .title = title_owned orelse "",
                .body = body_owned orelse "",
            }, .{})) |payload| {
                defer inst.alloc.free(payload);
                emitEvent("pushNotification", payload);
            } else |_| {}
            if (completion) |block| {
                const blk: *const PushPresentBlock = @ptrCast(@alignCast(block));
                if (blk.invoke) |invoke| {
                    const raw: *anyopaque = @ptrCast(@constCast(blk));
                    invoke(raw, opts);
                }
            }
            ilog("[ios] push foreground opts={d}", .{opts});
        }

        // ------------------------------------------------------------------
        // v0.11.0：条码 / 二维码扫描（相机 → mobileBarcode 事件）
        // ------------------------------------------------------------------
        fn startBarcode(alloc: std.mem.Allocator, a: MobileArgs, window_id: u32) ![]u8 {
            if (a.request_id.len == 0) return error.MissingRequestId;
            if (inst.barcode_vc != null) return error.BarcodeInProgress;
            const root = inst.vcForWindow(window_id) orelse return error.NoRootViewController;

            // 相机授权：2=denied、1=restricted；未决定(0)时 startRunning 会弹系统提示
            const status: c_long = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) c_long)(
                objc.cls("AVCaptureDevice"),
                objc.sel("authorizationStatusForMediaType:"),
                objc.nsStringZ("vide"),
            );
            if (status == 2) return error.BarcodePermissionDenied;
            if (status == 1) return error.BarcodePermissionRestricted;

            const vc = objc.allocInit(objc.cls("ZiltBarcodeVC"));
            inst.barcode_vc = vc;
            inst.barcode_win = window_id;
            inst.barcode_request = try inst.alloc.dupe(u8, a.request_id);

            // 全屏弹出（相机页不需要用户拖动关闭）
            _ = objc.msgSend(*const fn (Id, Sel, c_long) callconv(.c) void)(
                vc, objc.sel("setModalPresentationStyle:"), @as(c_long, 0),
            );
            _ = objc.msgSend(*const fn (Id, Sel, Id, bool, ?Id) callconv(.c) void)(
                root,
                objc.sel("presentViewController:animated:completion:"),
                vc,
                true,
                @as(?Id, null),
            );
            ilog("[ios] barcode presented id={s} win={d}", .{ a.request_id, window_id });
            return std.fmt.allocPrint(alloc, "{{\"ok\":true,\"pending\":true,\"requestId\":{f}}}", .{
                std.json.fmt(a.request_id, .{}),
            });
        }

        /// v0.11.2：`-ZiltDevURL http://<host>.local:5173` 启动参数（NSUserDefaults 自动接管）。
        /// 给 `.local` 主机名是为了 ATS 只需 `NSAllowsLocalNetworking`，不全局放开明文。
        fn devUrlOverride() ?[]u8 {
            const defaults = msg0(Id, objc.cls("NSUserDefaults"), "standardUserDefaults");
            const v = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) ?Id)(
                defaults, objc.sel("stringForKey:"), objc.nsStringZ("ZiltDevURL"),
            ) orelse return null;
            const out = nsToUtf8(inst.alloc, v) catch return null;
            if (out.len == 0) {
                inst.alloc.free(out);
                return null;
            }
            return out;
        }

        fn onBarcodeViewDidLoad(self: Id, _: Sel) callconv(.c) void {
            const view = msg0(Id, self, "view");
            _ = msg1(void, view, "setBackgroundColor:", msg0(Id, objc.cls("UIColor"), "blackColor"));

            const dev = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) Id)(
                objc.cls("AVCaptureDevice"), objc.sel("defaultDeviceWithMediaType:"), objc.nsStringZ("vide"),
            );
            if (@intFromPtr(dev) == 0) {
                finishBarcodeErr("BarcodeUnavailable");
                return;
            }
            const input = objc.msgSend(*const fn (Id, Sel, Id, ?*?Id) callconv(.c) ?Id)(
                objc.cls("AVCaptureDeviceInput"), objc.sel("deviceInputWithDevice:error:"), dev, null,
            );
            const inp = input orelse {
                finishBarcodeErr("BarcodeUnavailable");
                return;
            };

            const session = objc.allocInit(objc.cls("AVCaptureSession"));
            inst.barcode_session = session;
            _ = msg1(void, session, "addInput:", inp);

            const output = objc.allocInit(objc.cls("AVCaptureMetadataOutput"));
            _ = msg1(void, session, "addOutput:", output);
            // 委托队列必须是有效串行队列：`dispatch_get_main_queue` 是 libdispatch 的
            // inline（链接期没有这个符号），所以自建一条串行队列，回调里再回主线程。
            const q = dispatch_queue_create("app.zilt.barcode", null);
            if (q) |queue| inst.barcode_queue = queue;
            _ = objc.msgSend(*const fn (Id, Sel, Id, ?*anyopaque) callconv(.c) void)(
                output, objc.sel("setMetadataObjectsDelegate:queue:"), self, inst.barcode_queue,
            );
            // 常用码制：QR / EAN13 / EAN8 / Code128 / Code39 / PDF417（只设设备支持的类型，
            // 设不支持的类型会抛异常）
            const types = objc.allocInit(objc.cls("NSMutableArray"));
            const available = msg0(Id, output, "availableMetadataObjectTypes");
            const names = [_][*:0]const u8{
                "org.iso.QRCode", "org.gs1.EAN-13", "org.gs1.EAN-8",
                "org.iso.Code128", "org.iso.Code39", "org.iso.PDF417",
            };
            for (names) |n| {
                const ns = objc.nsStringZ(n);
                if (msg1(bool, available, "containsObject:", ns)) {
                    _ = msg1(void, types, "addObject:", ns);
                }
            }
            if (msg0(c_ulong, types, "count") > 0) {
                _ = msg1(void, output, "setMetadataObjectTypes:", types);
            }

            // 预览层
            const layer = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) Id)(
                objc.cls("AVCaptureVideoPreviewLayer"), objc.sel("layerWithSession:"), session,
            );
            const b = structMsg(Rect, view, "bounds");
            _ = objc.msgSend(*const fn (Id, Sel, Rect) callconv(.c) void)(layer, objc.sel("setFrame:"), b);
            // kCALayerWidthSizable(2) | kCALayerHeightSizable(16)
            _ = objc.msgSend(*const fn (Id, Sel, c_ulong) callconv(.c) void)(layer, objc.sel("setAutoresizingMask:"), 18);
            const vl = msg0(Id, view, "layer");
            _ = msg1(void, vl, "addSublayer:", layer);

            // 取消按钮（右下角，避免遮挡取景）
            const btn = objc.msgSend(*const fn (Id, Sel, c_long) callconv(.c) Id)(
                objc.cls("UIButton"), objc.sel("buttonWithType:"), @as(c_long, 1),
            );
            _ = objc.msgSend(*const fn (Id, Sel, Id, c_ulong) callconv(.c) void)(
                btn, objc.sel("setTitle:forState:"), objc.nsStringZ("取消"), @as(c_ulong, 0),
            );
            _ = objc.msgSend(*const fn (Id, Sel, Rect) callconv(.c) void)(
                btn, objc.sel("setFrame:"), Rect{ .origin = .{ .x = b.size.width - 96, .y = b.size.height - 88 }, .size = .{ .width = 88, .height = 44 } },
            );
            _ = objc.msgSend(*const fn (Id, Sel, Id, Id, c_ulong) callconv(.c) void)(
                btn, objc.sel("addTarget:action:forControlEvents:"), self, objc.sel("cancelTapped"), @as(c_ulong, 64),
            );
            _ = msg1(void, view, "addSubview:", btn);

            _ = msg0(void, session, "startRunning");
            ilog("[ios] barcode session started", .{});
        }

        fn onBarcodeLayout(self: Id, _: Sel) callconv(.c) void {
            const view = msg0(Id, self, "view");
            const vl = msg0(?Id, view, "layer");
            if (vl) |layer| {
                const subs = msg0(?Id, layer, "sublayers");
                if (subs) |sublayers| {
                    const n = msg0(c_ulong, sublayers, "count");
                    if (n > 0) {
                        const first = msg1(Id, sublayers, "objectAtIndex:", @as(c_ulong, 0));
                        const b = structMsg(Rect, view, "bounds");
                        _ = objc.msgSend(*const fn (Id, Sel, Rect) callconv(.c) void)(first, objc.sel("setFrame:"), b);
                    }
                }
            }
        }

        fn onBarcodeOutput(_: Id, _: Sel, _: Id, objects: Id, _: Id) callconv(.c) void {
            if (inst.barcode_vc == null) return;
            const count: c_ulong = msg0(c_ulong, objects, "count");
            if (count == 0) return;
            const obj = msg1(Id, objects, "objectAtIndex:", @as(c_ulong, 0));
            const value = msg0(?Id, obj, "stringValue");
            const kind = msg0(?Id, obj, "type");
            const v = if (value) |id| nsToUtf8(inst.alloc, id) catch "" else "";
            defer if (v.len > 0) inst.alloc.free(v);
            const t = if (kind) |id| nsToUtf8(inst.alloc, id) catch "" else "";
            defer if (t.len > 0) inst.alloc.free(t);
            // 先暂存（回调在自建串行队列上），回主线程再做 UI + 事件
            if (inst.barcode_value) |old| inst.alloc.free(old);
            inst.barcode_value = inst.alloc.dupe(u8, v) catch null;
            if (inst.barcode_format) |old| inst.alloc.free(old);
            inst.barcode_format = inst.alloc.dupe(u8, t) catch null;
            const vc = inst.barcode_vc orelse return;
            _ = objc.msgSend(*const fn (Id, Sel, Sel, Id, bool) callconv(.c) void)(
                vc, objc.sel("performSelectorOnMainThread:withObject:waitUntilDone:"),
                objc.sel("ziltFinishOnMain"), @as(Id, objc.nsStringZ("")), false,
            );
        }

        fn onBarcodeCancelTapped(_: Id, _: Sel, _: Id) callconv(.c) void {
            finishBarcodeCancel();
        }

        fn onBarcodeFinishOnMain(_: Id, _: Sel) callconv(.c) void {
            const v = inst.barcode_value orelse "";
            const f = inst.barcode_format orelse "";
            finishBarcodeOk(v, f);
            if (inst.barcode_value) |old| inst.alloc.free(old);
            inst.barcode_value = null;
            if (inst.barcode_format) |old| inst.alloc.free(old);
            inst.barcode_format = null;
        }

        fn finishBarcodeOk(value: []const u8, format: []const u8) void {
            const rid = inst.barcode_request orelse return;
            defer {
                inst.alloc.free(rid);
                inst.barcode_request = null;
            }
            stopBarcodeUi();
            const payload = std.fmt.allocPrint(inst.alloc,
                "{{\"requestId\":{f},\"ok\":true,\"value\":{f},\"format\":{f}}}",
                .{ std.json.fmt(rid, .{}), std.json.fmt(value, .{}), std.json.fmt(format, .{}) }) catch return;
            defer inst.alloc.free(payload);
            ilog("[ios] barcode detected format={s}", .{format});
            emitEventTo(inst.barcode_win, "mobileBarcode", payload);
        }

        fn finishBarcodeCancel() void {
            const rid = inst.barcode_request orelse return;
            defer {
                inst.alloc.free(rid);
                inst.barcode_request = null;
            }
            stopBarcodeUi();
            const payload = std.fmt.allocPrint(inst.alloc,
                "{{\"requestId\":{f},\"ok\":false,\"cancelled\":true}}",
                .{std.json.fmt(rid, .{})}) catch return;
            defer inst.alloc.free(payload);
            ilog("[ios] barcode cancelled", .{});
            emitEventTo(inst.barcode_win, "mobileBarcode", payload);
        }

        fn finishBarcodeErr(name: []const u8) void {
            const rid = inst.barcode_request orelse return;
            defer {
                inst.alloc.free(rid);
                inst.barcode_request = null;
            }
            stopBarcodeUi();
            const payload = std.fmt.allocPrint(inst.alloc,
                "{{\"requestId\":{f},\"ok\":false,\"error\":{f}}}",
                .{ std.json.fmt(rid, .{}), std.json.fmt(name, .{}) }) catch return;
            defer inst.alloc.free(payload);
            ilog("[ios] barcode error {s}", .{name});
            emitEventTo(inst.barcode_win, "mobileBarcode", payload);
        }

        fn stopBarcodeUi() void {
            if (inst.barcode_session) |sess| {
                _ = msg0(void, sess, "stopRunning");
                inst.barcode_session = null;
            }
            if (inst.barcode_vc) |vc| {
                _ = objc.msgSend(*const fn (Id, Sel, bool, ?Id) callconv(.c) void)(
                    vc, objc.sel("dismissViewControllerAnimated:completion:"), true, @as(?Id, null),
                );
                inst.barcode_vc = null;
            }
        }

        fn presentPicker(alloc: std.mem.Allocator, a: MobileArgs, window_id: u32) ![]u8 {
            if (a.request_id.len == 0) return error.MissingRequestId;
            if (inst.pending_pick_id != null) return error.PickInProgress;
            inst.pending_pick_id = try inst.alloc.dupe(u8, a.request_id);
            inst.pending_pick_mode = .import;
            inst.pending_pick_win = window_id;
            errdefer {
                inst.alloc.free(inst.pending_pick_id.?);
                inst.pending_pick_id = null;
                inst.pending_pick_mode = .import;
            }

            const root = inst.vcForWindow(window_id) orelse return error.NoRootViewController;
            if (std.mem.eql(u8, a.kind, "image")) {
                const picker = objc.allocInit(objc.cls("UIImagePickerController"));
                _ = msg1(void, picker, "setSourceType:", @as(c_long, 0)); // photoLibrary
                const types = objc.allocInit(objc.cls("NSMutableArray"));
                _ = msg1(void, types, "addObject:", objc.nsStringZ("public.image"));
                _ = msg1(void, picker, "setMediaTypes:", types);
                if (inst.image_picker_delegate == null) {
                    inst.image_picker_delegate = objc.allocInit(objc.cls("ZiltImagePickerDelegate"));
                }
                _ = msg1(void, picker, "setDelegate:", inst.image_picker_delegate.?);
                _ = objc.msgSend(*const fn (Id, Sel, Id, bool, ?Id) callconv(.c) void)(
                    root,
                    objc.sel("presentViewController:animated:completion:"),
                    picker,
                    true,
                    @as(?Id, null),
                );
            } else {
                const types = objc.allocInit(objc.cls("NSMutableArray"));
                _ = msg1(void, types, "addObject:", objc.nsStringZ("public.item"));
                const picker = objc.msgSend(*const fn (Id, Sel, Id, c_long) callconv(.c) Id)(
                    msg0(Id, objc.cls("UIDocumentPickerViewController"), "alloc"),
                    objc.sel("initWithDocumentTypes:inMode:"),
                    types,
                    0, // UIDocumentPickerModeImport（系统复制到沙盒）
                );
                _ = msg1(void, picker, "setAllowsMultipleSelection:", a.multiple);
                if (inst.doc_picker_delegate == null) {
                    inst.doc_picker_delegate = objc.allocInit(objc.cls("ZiltDocumentPickerDelegate"));
                }
                _ = msg1(void, picker, "setDelegate:", inst.doc_picker_delegate.?);
                _ = objc.msgSend(*const fn (Id, Sel, Id, bool, ?Id) callconv(.c) void)(
                    root,
                    objc.sel("presentViewController:animated:completion:"),
                    picker,
                    true,
                    @as(?Id, null),
                );
            }
            ilog("[ios] pick presented kind={s} multiple={s} id={s}", .{
                a.kind, boolStr(a.multiple), a.request_id,
            });
            return std.fmt.allocPrint(alloc, "{{\"ok\":true,\"pending\":true,\"requestId\":{f}}}", .{
                std.json.fmt(a.request_id, .{}),
            });
        }

        // ------------------------------------------------------------------
        // v0.10.9：保存文件 / 选择文件夹（复用 UIDocumentPicker delegate）
        // ------------------------------------------------------------------
        fn presentSave(alloc: std.mem.Allocator, a: MobileArgs, window_id: u32) ![]u8 {
            if (a.request_id.len == 0) return error.MissingRequestId;
            if (a.path.len == 0) return error.MissingPath;
            if (inst.pending_pick_id != null) return error.PickInProgress;

            inst.pending_pick_id = try inst.alloc.dupe(u8, a.request_id);
            inst.pending_pick_mode = .save;
            inst.pending_pick_win = window_id;
            errdefer {
                inst.alloc.free(inst.pending_pick_id.?);
                inst.pending_pick_id = null;
                inst.pending_pick_mode = .import;
            }
            const root = inst.vcForWindow(window_id) orelse return error.NoRootViewController;
            const urls = objc.allocInit(objc.cls("NSMutableArray"));
            const url = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) Id)(
                objc.cls("NSURL"),
                objc.sel("fileURLWithPath:"),
                objc.nsString(a.path.ptr, a.path.len),
            );
            _ = msg1(void, urls, "addObject:", url);
            const picker = objc.msgSend(*const fn (Id, Sel, Id, bool) callconv(.c) Id)(
                msg0(Id, objc.cls("UIDocumentPickerViewController"), "alloc"),
                objc.sel("initForExportingURLs:asCopy:"),
                urls,
                true,
            );
            if (@intFromPtr(picker) == 0) return error.SaveUnavailable;
            if (inst.doc_picker_delegate == null) {
                inst.doc_picker_delegate = objc.allocInit(objc.cls("ZiltDocumentPickerDelegate"));
            }
            _ = msg1(void, picker, "setDelegate:", inst.doc_picker_delegate.?);
            _ = objc.msgSend(*const fn (Id, Sel, Id, bool, ?Id) callconv(.c) void)(
                root,
                objc.sel("presentViewController:animated:completion:"),
                picker,
                true,
                @as(?Id, null),
            );
            ilog("[ios] save presented src={s} name={s} id={s}", .{ a.path, a.suggested_name, a.request_id });
            return std.fmt.allocPrint(alloc, "{{\"ok\":true,\"pending\":true,\"requestId\":{f}}}", .{
                std.json.fmt(a.request_id, .{}),
            });
        }

        fn presentPickFolder(alloc: std.mem.Allocator, a: MobileArgs, window_id: u32) ![]u8 {
            if (a.request_id.len == 0) return error.MissingRequestId;
            if (inst.pending_pick_id != null) return error.PickInProgress;
            inst.pending_pick_id = try inst.alloc.dupe(u8, a.request_id);
            inst.pending_pick_mode = .folder;
            inst.pending_pick_win = window_id;
            errdefer {
                inst.alloc.free(inst.pending_pick_id.?);
                inst.pending_pick_id = null;
                inst.pending_pick_mode = .import;
            }
            const root = inst.vcForWindow(window_id) orelse return error.NoRootViewController;
            const types = objc.allocInit(objc.cls("NSMutableArray"));
            _ = msg1(void, types, "addObject:", objc.nsStringZ("public.folder"));
            const picker = objc.msgSend(*const fn (Id, Sel, Id, c_long) callconv(.c) Id)(
                msg0(Id, objc.cls("UIDocumentPickerViewController"), "alloc"),
                objc.sel("initWithDocumentTypes:inMode:"),
                types,
                0, // UIDocumentPickerModeOpen
            );
            if (@intFromPtr(picker) == 0) return error.FolderPickerUnavailable;
            _ = msg1(void, picker, "setAllowsMultipleSelection:", false);
            if (inst.doc_picker_delegate == null) {
                inst.doc_picker_delegate = objc.allocInit(objc.cls("ZiltDocumentPickerDelegate"));
            }
            _ = msg1(void, picker, "setDelegate:", inst.doc_picker_delegate.?);
            _ = objc.msgSend(*const fn (Id, Sel, Id, bool, ?Id) callconv(.c) void)(
                root,
                objc.sel("presentViewController:animated:completion:"),
                picker,
                true,
                @as(?Id, null),
            );
            ilog("[ios] pickFolder presented id={s}", .{a.request_id});
            return std.fmt.allocPrint(alloc, "{{\"ok\":true,\"pending\":true,\"requestId\":{f}}}", .{
                std.json.fmt(a.request_id, .{}),
            });
        }

        fn onDocumentsPicked(_: Id, _: Sel, _: Id, urls: Id) callconv(.c) void {
            const count: c_ulong = msg0(c_ulong, urls, "count");
            if (inst.pending_pick_mode != .import) {
                if (count == 0) {
                    finishPickPath(inst.pending_pick_mode, "", true);
                    return;
                }
                const url = msg1(Id, urls, "objectAtIndex:", @as(c_ulong, 0));
                if (inst.pending_pick_mode == .folder) {
                    _ = msg0(bool, url, "startAccessingSecurityScopedResource");
                }
                const p = msg0(?Id, url, "path") orelse {
                    finishPickPath(inst.pending_pick_mode, "", true);
                    return;
                };
                const path = nsToUtf8(inst.alloc, p) catch "";
                defer {
                    if (path.len > 0) inst.alloc.free(path);
                }
                finishPickPath(inst.pending_pick_mode, path, false);
                return;
            }
            var files: std.ArrayListUnmanaged([]u8) = .empty;
            defer {
                for (files.items) |item| inst.alloc.free(item);
                files.deinit(inst.alloc);
            }
            var i: u32 = 0;
            while (i < count) : (i += 1) {
                const url = msg1(Id, urls, "objectAtIndex:", @as(c_ulong, i));
                if (copyPickedUrl(url)) |record| files.append(inst.alloc, record) catch inst.alloc.free(record);
            }
            finishPick(files.items, false);
        }

        fn onDocumentPickerCancelled(_: Id, _: Sel, _: Id) callconv(.c) void {
            if (inst.pending_pick_mode != .import) {
                finishPickPath(inst.pending_pick_mode, "", true);
                return;
            }
            finishPick(&.{}, true);
        }

        fn finishPickPath(mode: PickMode, path: []const u8, cancelled: bool) void {
            const request_id = inst.pending_pick_id orelse return;
            defer {
                inst.alloc.free(request_id);
                inst.pending_pick_id = null;
                inst.pending_pick_mode = .import;
            }
            const mode_name = switch (mode) {
                .save => "save",
                .folder => "folder",
                else => "pick",
            };
            const p = std.json.Stringify.valueAlloc(inst.alloc, path, .{}) catch return;
            defer inst.alloc.free(p);
            const out = std.fmt.allocPrint(
                inst.alloc,
                "{{\"requestId\":{f},\"ok\":true,\"cancelled\":{s},\"mode\":\"{s}\",\"path\":{s},\"uri\":{s}}}",
                .{ std.json.fmt(request_id, .{}), boolStr(cancelled), mode_name, p, p },
            ) catch return;
            defer inst.alloc.free(out);
            ilog("[ios] picker {s} cancelled={s} path={s}", .{ mode_name, boolStr(cancelled), path });
            emitEventTo(inst.pending_pick_win, "mobilePick", out);
        }

        fn onImagePicked(_: Id, _: Sel, _: Id, info: Id) callconv(.c) void {
            var files: std.ArrayListUnmanaged([]u8) = .empty;
            defer {
                for (files.items) |item| inst.alloc.free(item);
                files.deinit(inst.alloc);
            }
            const key = objc.nsStringZ("UIImagePickerControllerOriginalImage");
            if (msg1(?Id, info, "objectForKey:", key)) |image| {
                if (UIImageJPEGRepresentation(image, 0.92)) |data| {
                    if (writePickedData("jpg", "image/jpeg", data)) |record| {
                        files.append(inst.alloc, record) catch inst.alloc.free(record);
                    }
                }
            }
            finishPick(files.items, false);
        }

        fn onImagePickerCancelled(_: Id, _: Sel, _: Id) callconv(.c) void {
            finishPick(&.{}, true);
        }

        fn finishPick(files: []const []const u8, cancelled: bool) void {
            const request_id = inst.pending_pick_id orelse return;
            defer {
                inst.alloc.free(request_id);
                inst.pending_pick_id = null;
            }
            var out: std.ArrayListUnmanaged(u8) = .empty;
            defer out.deinit(inst.alloc);
            out.appendSlice(inst.alloc, "{\"requestId\":") catch return;
            const rid = std.json.Stringify.valueAlloc(inst.alloc, request_id, .{}) catch return;
            defer inst.alloc.free(rid);
            out.appendSlice(inst.alloc, rid) catch return;
            out.appendSlice(inst.alloc, ",\"ok\":true,\"cancelled\":") catch return;
            out.appendSlice(inst.alloc, boolStr(cancelled)) catch return;
            out.appendSlice(inst.alloc, ",\"files\":[") catch return;
            for (files, 0..) |file, idx| {
                if (idx != 0) out.append(inst.alloc, ',') catch return;
                out.appendSlice(inst.alloc, file) catch return;
            }
            out.appendSlice(inst.alloc, "]}") catch return;
            ilog("[ios] pick done cancelled={s} files={d}", .{ boolStr(cancelled), files.len });
            emitEventTo(inst.pending_pick_win, "mobilePick", out.items);
        }

        fn pickedDir(alloc: std.mem.Allocator) ?[]u8 {
            const home_ns = NSHomeDirectory();
            const home = nsToUtf8(alloc, home_ns) catch return null;
            defer alloc.free(home);
            return std.fmt.allocPrint(alloc, "{s}/Documents/{s}/picked", .{ home, config.app_id }) catch null;
        }

        fn copyPickedUrl(url: Id) ?[]u8 {
            const path_ns = msg0(?Id, url, "path") orelse return null;
            const src = nsToUtf8(inst.alloc, path_ns) catch return null;
            defer inst.alloc.free(src);
            const name_ns = msg0(?Id, url, "lastPathComponent") orelse return null;
            const name = nsToUtf8(inst.alloc, name_ns) catch return null;
            defer inst.alloc.free(name);

            const dir = pickedDir(inst.alloc) orelse return null;
            defer inst.alloc.free(dir);
            mkdirPath(@ptrCast(&inst), dir);
            inst.pick_seq += 1;
            const dst = std.fmt.allocPrint(inst.alloc, "{s}/{d}-{s}", .{ dir, inst.pick_seq, name }) catch return null;
            defer inst.alloc.free(dst);

            const fm = msg0(Id, objc.cls("NSFileManager"), "defaultManager");
            const ok = objc.msgSend(*const fn (Id, Sel, Id, Id, ?*?Id) callconv(.c) bool)(
                fm,
                objc.sel("copyItemAtPath:toPath:error:"),
                objc.nsString(src.ptr, src.len),
                objc.nsString(dst.ptr, dst.len),
                null,
            );
            if (!ok) {
                ilog("[ios] pick copy failed: {s}", .{src});
                return null;
            }
            return fileRecord(inst.alloc, name, mimeForName(name), dst, fileSize(dst));
        }

        fn writePickedData(ext: []const u8, mime: []const u8, data: Id) ?[]u8 {
            const dir = pickedDir(inst.alloc) orelse return null;
            defer inst.alloc.free(dir);
            mkdirPath(@ptrCast(&inst), dir);
            inst.pick_seq += 1;
            const name = std.fmt.allocPrint(inst.alloc, "photo-{d}.{s}", .{ inst.pick_seq, ext }) catch return null;
            defer inst.alloc.free(name);
            const dst = std.fmt.allocPrint(inst.alloc, "{s}/{s}", .{ dir, name }) catch return null;
            defer inst.alloc.free(dst);
            const ok = objc.msgSend(*const fn (Id, Sel, Id, bool) callconv(.c) bool)(
                data,
                objc.sel("writeToFile:atomically:"),
                objc.nsString(dst.ptr, dst.len),
                true,
            );
            if (!ok) return null;
            const len: c_ulong = msg0(c_ulong, data, "length");
            return fileRecord(inst.alloc, name, mime, dst, @intCast(len));
        }

        fn fileRecord(alloc: std.mem.Allocator, name: []const u8, mime: []const u8, path: []const u8, size: u64) ?[]u8 {
            const n = std.json.Stringify.valueAlloc(alloc, name, .{}) catch return null;
            defer alloc.free(n);
            const m = std.json.Stringify.valueAlloc(alloc, mime, .{}) catch return null;
            defer alloc.free(m);
            const p = std.json.Stringify.valueAlloc(alloc, path, .{}) catch return null;
            defer alloc.free(p);
            return std.fmt.allocPrint(alloc, "{{\"name\":{s},\"mime\":{s},\"size\":{d},\"path\":{s}}}", .{
                n, m, size, p,
            }) catch null;
        }

        fn fileSize(path: []const u8) u64 {
            const fm = msg0(Id, objc.cls("NSFileManager"), "defaultManager");
            const attrs = objc.msgSend(*const fn (Id, Sel, Id, ?*?Id) callconv(.c) ?Id)(
                fm,
                objc.sel("attributesOfItemAtPath:error:"),
                objc.nsString(path.ptr, path.len),
                null,
            ) orelse return 0;
            const key = objc.nsStringZ("NSFileSize");
            const num = msg1(?Id, attrs, "objectForKey:", key) orelse return 0;
            return msg0(u64, num, "unsignedLongLongValue");
        }

        fn mimeForName(name: []const u8) []const u8 {
            const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return "application/octet-stream";
            const ext = name[dot + 1 ..];
            if (std.ascii.eqlIgnoreCase(ext, "png")) return "image/png";
            if (std.ascii.eqlIgnoreCase(ext, "jpg") or std.ascii.eqlIgnoreCase(ext, "jpeg")) return "image/jpeg";
            if (std.ascii.eqlIgnoreCase(ext, "gif")) return "image/gif";
            if (std.ascii.eqlIgnoreCase(ext, "webp")) return "image/webp";
            if (std.ascii.eqlIgnoreCase(ext, "pdf")) return "application/pdf";
            if (std.ascii.eqlIgnoreCase(ext, "json")) return "application/json";
            if (std.ascii.eqlIgnoreCase(ext, "txt")) return "text/plain";
            if (std.ascii.eqlIgnoreCase(ext, "html")) return "text/html";
            if (std.ascii.eqlIgnoreCase(ext, "js")) return "application/javascript";
            if (std.ascii.eqlIgnoreCase(ext, "css")) return "text/css";
            return "application/octet-stream";
        }

        fn shareSheet(alloc: std.mem.Allocator, text: []const u8, url: []const u8, title: []const u8, window_id: u32) ![]u8 {
            const items = objc.allocInit(objc.cls("NSMutableArray"));
            var n: u32 = 0;
            if (text.len > 0) {
                _ = msg1(void, items, "addObject:", objc.nsString(text.ptr, text.len));
                n += 1;
            }
            if (url.len > 0) {
                const nsurl = msg1(Id, objc.cls("NSURL"), "URLWithString:", objc.nsString(url.ptr, url.len));
                _ = msg1(void, items, "addObject:", nsurl);
                n += 1;
            }
            if (n == 0) return error.EmptySharePayload;
            const vc_raw = msg0(Id, objc.cls("UIActivityViewController"), "alloc");
            const activity = objc.msgSend(*const fn (Id, Sel, Id, ?Id) callconv(.c) Id)(
                vc_raw,
                objc.sel("initWithActivityItems:applicationActivities:"),
                items,
                @as(?Id, null),
            );
            const root = inst.vcForWindow(window_id) orelse return error.NoRootViewController;
            // iPad 需要 popover 锚点，否则 present 会崩
            const view = msg0(Id, root, "view");
            if (msg0(?Id, activity, "popoverPresentationController")) |pop| {
                _ = msg1(void, pop, "setSourceView:", view);
            }
            _ = objc.msgSend(*const fn (Id, Sel, Id, bool, ?Id) callconv(.c) void)(
                root,
                objc.sel("presentViewController:animated:completion:"),
                activity,
                true,
                @as(?Id, null),
            );
            ilog("[ios] share ok=true items={d} title={s}", .{ n, title });
            return alloc.dupe(u8, "{\"ok\":true}");
        }

        fn haptic(alloc: std.mem.Allocator, style: []const u8) ![]u8 {
            const s_val: c_long = if (std.mem.eql(u8, style, "light"))
                0
            else if (std.mem.eql(u8, style, "heavy"))
                2
            else
                1; // medium
            const gen = objc.msgSend(*const fn (Id, Sel, c_long) callconv(.c) Id)(
                msg0(Id, objc.cls("UIImpactFeedbackGenerator"), "alloc"),
                objc.sel("initWithStyle:"),
                s_val,
            );
            _ = msg0(void, gen, "impactOccurred");
            ilog("[ios] haptic ok=true style={s}", .{style});
            const out = try std.fmt.allocPrint(alloc, "{{\"ok\":true,\"style\":\"{s}\"}}", .{style});
            return out;
        }

        fn notifShow(_: *anyopaque, _: u32, options: notification.Options) anyerror!void {
            const center = msg0(Id, objc.cls("UNUserNotificationCenter"), "currentNotificationCenter");
            // 授权请求的完成回调是 block；nil 合法（不关心结果，状态由系统设置页体现）
            _ = objc.msgSend(*const fn (Id, Sel, c_ulong, ?Id) callconv(.c) void)(
                center,
                objc.sel("requestAuthorizationWithOptions:completionHandler:"),
                1 | 2 | 4 | 8, // badge|sound|alert|provisional
                @as(?Id, null),
            );
            const content = objc.allocInit(objc.cls("UNMutableNotificationContent"));
            _ = msg1(void, content, "setTitle:", objc.nsString(options.title.ptr, options.title.len));
            _ = msg1(void, content, "setBody:", objc.nsString(options.body.ptr, options.body.len));
            const req = objc.msgSend(*const fn (Id, Sel, Id, Id, ?Id) callconv(.c) Id)(
                objc.cls("UNNotificationRequest"),
                objc.sel("requestWithIdentifier:content:trigger:"),
                objc.nsStringZ("zilt-local"),
                content,
                @as(?Id, null),
            );
            _ = objc.msgSend(*const fn (Id, Sel, Id, ?Id) callconv(.c) void)(
                center,
                objc.sel("addNotificationRequest:withCompletionHandler:"),
                req,
                @as(?Id, null),
            );
            ilog("[ios] notification requested title={s}", .{options.title});
        }

        fn systemEntry(_: *anyopaque, window_id: u32, alloc: std.mem.Allocator, req: system_api.Request) anyerror!system_api.Result {
            switch (req) {
                .info => |kind| return system_api.Result{ .json = try infoJson(alloc, kind) },
                .store => |op| {
                    const session = if (inst.store) |*s| s else return error.StoreNotAvailable;
                    return session.handle(op, alloc);
                },
                // v0.10.4：运行时授权（list / grant / revoke），落盘 acl.json
                .acl => |op| return inst.acl.runOp(op, alloc),
                // v0.10.4：受限文件访问（仅 app 私有 scope；集合外 → ScopeUnavailable）
                .fs => |op| return fs_shared.runOp(fsEnv(), op, alloc),
                // v0.12.0：SQL（系统 SQLite 静态链接；语义与桌面 sqlite_ffi 同一实现）
                .sql => |op| return runSqlOp(op, alloc),
                // v0.10.5：HTTP（NSURLSession + delegate → httpResponse/httpChunk 事件）
                .http => |op| return runHttpOp(op, alloc, window_id),
                // v0.12.1：WebSocket（NSURLSessionWebSocketTask → wsEvent 事件）
                .ws => |op| return runWsOp(op, alloc, window_id),
                else => return error.SystemNotAvailable,
            }
        }

        // ------------------------------------------------------------------
        // v0.12.0：SQL（系统 SQLite；与桌面同一份 sqlite_ffi 语义）
        //
        // iOS 通过 `-lsqlite3` 链接系统 SQLite（见 sqlite_ffi.zig 的 loadStatic）：
        // query → 行集 JSON、execute → {changes,last_id}、migrate 事务化并写
        // PRAGMA user_version；打开/语法/绑定失败统一映射 `SqliteFailed`。
        // 数据库路径由前端传入：仅应用沙盒可写路径可用（越界由 iOS 沙盒拒绝）。
        // ------------------------------------------------------------------

        fn runSqlOp(op: system_api.SqlOp, alloc: std.mem.Allocator) !system_api.Result {
            {
                const sql_drivers = @import("../../sql_drivers.zig");
                if (sql_drivers.engineOf(op) != .sqlite) return sql_drivers.runSqlNetworkOp(op, alloc);
            }
            if (op == .migrate) {
                const m = op.migrate;
                sqlite.migrate(alloc, m.db, m.statements, m.version) catch |e| {
                    ilog("[sql] migrate failed: {s} (db={s})", .{ @errorName(e), m.db });
                    return error.SqliteFailed;
                };
                ilog("[sql] migrated to v{d} ({d} statements)", .{ m.version, m.statements.len });
                return .{ .ok = true };
            }
            const q = switch (op) {
                .query => |x| x,
                .execute => |x| x,
                .migrate => unreachable,
            };
            const want_rows = op == .query;
            const out = sqlite.run(alloc, q.db, q.sql, q.params, want_rows) catch |e| {
                ilog("[sql] {s} failed: {s} (db={s})", .{ @tagName(op), @errorName(e), q.db });
                return error.SqliteFailed;
            };
            return .{ .json = out };
        }

        // ------------------------------------------------------------------
        // v0.12.1：WebSocket（Swift `ZiltWebSocketHub` → NSURLSessionWebSocketTask）
        //
        // 语义与桌面一致：
        //   * `insecure_tls` 不支持 → `InsecureTlsUnsupported`（系统信任链）；
        //   * ACL 复用 `http` scope（`aclAllowed("http", url)`，与桌面 ws 同策略）；
        //   * open / message / close / error 全走 `wsEvent`（id/kind/data/binary/code/err），
        //     事件只回发起窗口（ws_bridge 的 id→窗口映射）；
        //   * 失败/关闭后映射释放；文本消息为 UTF-8，二进制消息 data 为 base64 + binary:true。
        // ------------------------------------------------------------------

        fn wsEmit(win: u32, payload: []const u8) void {
            emitEventTo(win, "wsEvent", payload);
        }

        fn runWsOp(op: system_api.WsOp, alloc: std.mem.Allocator, window_id: u32) !system_api.Result {
            switch (op) {
                .connect => |req| {
                    if (!aclAllowed("http", req.url)) {
                        ilog("[ws] denied: {s}", .{req.url});
                        return error.PermissionDenied;
                    }
                    if (req.insecure_tls) return error.InsecureTlsUnsupported;
                    const id = if (req.id != 0) req.id else blk: {
                        const v = inst.next_ws_id_seq;
                        inst.next_ws_id_seq += 1;
                        break :blk v;
                    };
                    if (!ws_bridge.connect(id, window_id, req.url, req.headers)) {
                        ilog("[ws] connect failed id={d} url={s}", .{ id, req.url });
                        return error.WsUnavailable;
                    }
                    ilog("[ios] [ws] connect id={d} {s}", .{ id, req.url });
                    return .{ .json = try std.fmt.allocPrint(alloc, "{{\"id\":{d}}}", .{id}) };
                },
                .send => |req| {
                    if (!ws_bridge.send(req.id, req.data)) return error.WsSendFailed;
                    return .{ .ok = true };
                },
                .close => |req| {
                    if (!ws_bridge.close(req.id, req.code, req.reason)) return error.WsNotFound;
                    return .{ .ok = true };
                },
            }
        }

        // ------------------------------------------------------------------
        // v0.10.5：HTTP（NSURLSession）
        //
        // 用 delegate 而非 block：仓库刻意不依赖 block ABI（macOS 侧同样用
        // performSelectorOnMainThread 做 marshal）。delegateQueue 传 mainQueue，
        // 于是 didReceiveData / didCompleteWithError 都在主线程，状态表无需加锁。
        //
        // 边界（刻意不做假实现）：
        //   * `insecure_tls` **不支持** → `InsecureTlsUnsupported`（ATS 归系统）。
        //   * `upload_resumable` 不做 → `UploadResumableNotAvailable`。
        //   * `follow_redirects = false` **不支持** → `FollowRedirectsUnsupported`。
        //     不跟随重定向要在 `willPerformHTTPRedirection:` 里回调 completionHandler(nil)，
        //     而那是 block 调用——本仓库没有 block 调用支持，且无法在本机验证 ABI。
        //     静默跟随等于把「不跟随」变成「跟随」，故显式拒绝。
        //   * 明文 http：iOS 没有 `NetworkSecurityPolicy` 那样的运行时查询接口，
        //     只能事后映射——ATS 拦截（NSURLError -1022）转成 `CleartextNotAllowed`，
        //     避免用户看到无法定位的失败。
        // ------------------------------------------------------------------

        const HttpCtx = struct {
            task: Id,
            id: i64,
            stream: bool,
            /// v0.10.10：发起请求的窗口（事件只回这一个窗口）
            win: u32 = 1,
            seq: u64 = 0,
            buf: std.ArrayListUnmanaged(u8) = .empty,
        };

        fn runHttpOp(op: system_api.HttpOp, alloc: std.mem.Allocator, window_id: u32) !system_api.Result {
            const req = switch (op) {
                .request => |r| r,
                .upload_resumable => return error.UploadResumableNotAvailable,
            };
            if (!aclAllowed("http", req.url)) {
                ilog("[http] denied: {s}", .{req.url});
                return error.PermissionDenied;
            }
            if (req.insecure_tls) return error.InsecureTlsUnsupported;
            if (!req.follow_redirects) return error.FollowRedirectsUnsupported;
            return httpDispatch(req, alloc, window_id);
        }

        fn httpSession() ?Id {
            if (inst.http_session) |s| return s;
            const cfg = msg0(Id, objc.cls("NSURLSessionConfiguration"), "defaultSessionConfiguration");
            const delegate = inst.http_delegate orelse blk: {
                const d = objc.allocInit(objc.cls("ZiltHttpSessionDelegate"));
                inst.http_delegate = d;
                break :blk d;
            };
            const main_queue = msg0(Id, objc.cls("NSOperationQueue"), "mainQueue");
            const session = objc.msgSend(*const fn (Id, Sel, Id, Id, Id) callconv(.c) Id)(
                objc.cls("NSURLSession"),
                objc.sel("sessionWithConfiguration:delegate:delegateQueue:"),
                cfg,
                delegate,
                main_queue,
            );
            inst.http_session = session;
            return session;
        }

        fn httpDispatch(req: system_api.HttpRequest, alloc: std.mem.Allocator, window_id: u32) !system_api.Result {
            const session = httpSession() orelse return error.HttpNotAvailable;

            const url_str = objc.nsString(req.url.ptr, req.url.len);
            const url = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) Id)(
                objc.cls("NSURL"),
                objc.sel("URLWithString:"),
                url_str,
            );
            if (@intFromPtr(url) == 0) return error.InvalidUrl;
            const nsreq = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) Id)(
                objc.cls("NSMutableURLRequest"),
                objc.sel("requestWithURL:"),
                url,
            );
            if (@intFromPtr(nsreq) == 0) return error.HttpNotAvailable;

            _ = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) void)(
                nsreq,
                objc.sel("setHTTPMethod:"),
                objc.nsString(req.method.ptr, req.method.len),
            );
            // 资源超时（NSURLSession 的 timeoutInterval 覆盖整请求）
            objc.msgSend(*const fn (Id, Sel, f64) callconv(.c) void)(
                nsreq,
                objc.sel("setTimeoutInterval:"),
                @as(f64, @floatFromInt(req.timeout_ms)) / 1000.0,
            );

            const headers = try http_shared.parseHeaders(alloc, req.headers);
            defer alloc.free(headers);
            var body = try http_shared.buildBody(alloc, req);
            defer body.deinit(alloc);

            for (headers) |h| {
                // multipart 的 Content-Type 覆盖用户头
                if (body.content_type != null and std.ascii.eqlIgnoreCase(h.name, "content-type")) continue;
                if (h.name.len == 0) continue;
                if (std.mem.findAny(u8, h.name, "\r\n") != null) continue;
                if (std.mem.findAny(u8, h.value, "\r\n") != null) continue;
                objc.msgSend(*const fn (Id, Sel, Id, Id) callconv(.c) void)(
                    nsreq,
                    objc.sel("setValue:forHTTPHeaderField:"),
                    objc.nsString(h.value.ptr, h.value.len),
                    objc.nsString(h.name.ptr, h.name.len),
                );
            }
            if (body.content_type) |ct| {
                objc.msgSend(*const fn (Id, Sel, Id, Id) callconv(.c) void)(
                    nsreq,
                    objc.sel("setValue:forHTTPHeaderField:"),
                    objc.nsString(ct.ptr, ct.len),
                    objc.nsStringZ("Content-Type"),
                );
            }
            if (body.data.len > 0) {
                _ = objc.msgSend(*const fn (Id, Sel, Id) callconv(.c) void)(
                    nsreq,
                    objc.sel("setHTTPBody:"),
                    objc.nsData(body.data.ptr, body.data.len),
                );
            }

            const id = if (req.id != 0) req.id else blk: {
                const v = inst.next_http_id_seq;
                inst.next_http_id_seq += 1;
                break :blk v;
            };
            const task = msg1(Id, session, "dataTaskWithRequest:", nsreq);
            if (@intFromPtr(task) == 0) return error.HttpNotAvailable;

            inst.http_ctxs.append(inst.alloc, .{
                .task = task,
                .id = id,
                .stream = req.stream,
                .win = window_id,
            }) catch return error.OutOfMemory;
            if (req.upload_progress) {
                const total: u64 = body.data.len;
                emitHttpProgress(window_id, id, 0, total);
            }
            _ = msg0(void, task, "resume");
            return .{ .ok = true };
        }

        fn httpCtxFind(task: Id) ?*HttpCtx {
            for (inst.http_ctxs.items) |*c| {
                if (c.task == task) return c;
            }
            return null;
        }

        fn httpCtxTake(task: Id) ?HttpCtx {
            for (inst.http_ctxs.items, 0..) |*c, i| {
                if (c.task == task) return inst.http_ctxs.orderedRemove(i);
            }
            return null;
        }

        fn emitHttpProgress(window_id: u32, id: i64, written: u64, total: u64) void {
            const p = http_shared.progressPayload(inst.alloc, id, written, total) catch return;
            defer inst.alloc.free(p);
            emitEventTo(window_id, "httpUploadProgress", p);
        }

        fn emitHttpResponse(window_id: u32, id: i64, status: u16, body: []const u8, err: ?[]const u8) void {
            const p = http_shared.responsePayload(inst.alloc, id, status, body, err) catch return;
            defer inst.alloc.free(p);
            emitEventTo(window_id, "httpResponse", p);
        }

        /// `URLSession:dataTask:didReceiveData:`（主线程）
        fn onHttpData(_: Id, _: Sel, _: Id, task: Id, data: Id) callconv(.c) void {
            const ctx = httpCtxFind(task) orelse return;
            const len: c_ulong = msg0(c_ulong, data, "length");
            if (len == 0) return;
            const bytes = msg0(?[*]const u8, data, "bytes") orelse return;
            const chunk = bytes[0..@intCast(len)];
            if (ctx.stream) {
                const p = http_shared.chunkPayload(inst.alloc, ctx.id, ctx.seq, chunk) catch return;
                defer inst.alloc.free(p);
                ctx.seq += 1;
                emitEventTo(ctx.win, "httpChunk", p);
            } else {
                ctx.buf.appendSlice(inst.alloc, chunk) catch {
                    emitHttpResponse(ctx.win, ctx.id, 0, "", "OutOfMemory");
                    _ = httpCtxTake(task);
                    return;
                };
            }
        }

        /// `URLSession:task:didSendBodyData:totalBytesSent:totalBytesExpectedToSend:`（主线程）
        fn onHttpProgress(_: Id, _: Sel, _: Id, task: Id, _: i64, sent: i64, expected: i64) callconv(.c) void {
            const ctx = httpCtxFind(task) orelse return;
            if (sent < 0) return;
            emitHttpProgress(ctx.win, ctx.id, @intCast(sent), if (expected > 0) @intCast(expected) else @intCast(sent));
        }

        /// `URLSession:task:didCompleteWithError:`（主线程）
        fn onHttpComplete(_: Id, _: Sel, _: Id, task: Id, err: Id) callconv(.c) void {
            var ctx = httpCtxTake(task) orelse return;
            defer ctx.buf.deinit(inst.alloc);

            if (@intFromPtr(err) != 0) {
                // ATS 拦截（NSURLErrorAppTransportSecurityRequiresSecureConnection = -1022）
                // → 映射成可诊断的 CleartextNotAllowed（D-0.10-8）
                const code: c_long = msg0(c_long, err, "code");
                const name: []const u8 = if (code == -1022) "CleartextNotAllowed" else "HttpFailed";
                emitHttpResponse(ctx.win, ctx.id, 0, "", name);
                return;
            }

            var status: u16 = 0;
            const resp = msg0(Id, task, "response");
            if (@intFromPtr(resp) != 0) {
                const code: c_long = msg0(c_long, resp, "statusCode");
                if (code > 0 and code < 65536) status = @intCast(code);
            }
            if (ctx.stream) {
                // 流式：body 已在 httpChunk 里发完，httpResponse 的 body 为空
                emitHttpResponse(ctx.win, ctx.id, status, "", null);
            } else {
                emitHttpResponse(ctx.win, ctx.id, status, ctx.buf.items, null);
            }
        }

        /// 设备/系统信息（`window.zilt.system.info('os'|'monitors'|'all')`）。
        fn infoJson(alloc: std.mem.Allocator, kind: system_api.InfoKind) ![]u8 {
            const dev = msg0(Id, objc.cls("UIDevice"), "currentDevice");
            const name_ptr = try nsToUtf8(alloc, msg0(Id, dev, "systemName"));
            defer alloc.free(name_ptr);
            const ver_ptr = try nsToUtf8(alloc, msg0(Id, dev, "systemVersion"));
            defer alloc.free(ver_ptr);
            const model_ptr = try nsToUtf8(alloc, msg0(Id, dev, "model"));
            defer alloc.free(model_ptr);
            const screen = msg0(Id, objc.cls("UIScreen"), "mainScreen");
            const bounds = structMsg(Rect, screen, "bounds");
            const w: u32 = @intFromFloat(bounds.size.width);
            const h: u32 = @intFromFloat(bounds.size.height);
            // v0.9.3：电池 + 相机/麦克风权限（AVCaptureDevice 是同步查询）
            _ = msg1(void, dev, "setBatteryMonitoringEnabled:", true);
            const level: f32 = msg0(f32, dev, "batteryLevel");
            const bstate: c_long = msg0(c_long, dev, "batteryState");
            const cam: c_long = objc.msgSend(*const fn (*anyopaque, Sel, Id) callconv(.c) c_long)(
                @constCast(objc.cls("AVCaptureDevice")),
                objc.sel("authorizationStatusForMediaType:"),
                objc.nsStringZ("vide"),
            );
            const mic: c_long = objc.msgSend(*const fn (*anyopaque, Sel, Id) callconv(.c) c_long)(
                @constCast(objc.cls("AVCaptureDevice")),
                objc.sel("authorizationStatusForMediaType:"),
                objc.nsStringZ("soun"),
            );
            const os_json = try std.fmt.allocPrint(alloc, "{{\"name\":\"{s}\",\"version\":\"{s}\",\"arch\":\"arm64\",\"device\":\"{s}\",\"mobile\":true," ++
                "\"battery\":{{\"level\":{d},\"state\":{d}}},\"permissions\":{{\"camera\":{d},\"microphone\":{d}}}}}", .{ name_ptr, ver_ptr, model_ptr, @as(i64, @intFromFloat(@max(level, 0) * 100)), bstate, cam, mic });
            defer alloc.free(os_json);
            const monitors_json = try std.fmt.allocPrint(alloc, "[{{\"index\":0,\"primary\":true,\"width\":{d},\"height\":{d},\"scale\":1}}]", .{ w, h });
            defer alloc.free(monitors_json);
            return switch (kind) {
                .os => alloc.dupe(u8, os_json),
                .monitors => alloc.dupe(u8, monitors_json),
                .gpu => alloc.dupe(u8, "[]"),
                .all => std.fmt.allocPrint(alloc, "{{\"os\":{s},\"monitors\":{s}}}", .{ os_json, monitors_json }),
            };
        }

        fn rejectTo(window_id: u32, id: u64, name: []const u8) void {
            const resp = ipc.encodeReject(inst.alloc, id, name) catch return;
            defer inst.alloc.free(resp);
            inst.deliverTo(window_id, resp);
        }

        /// v0.10.10：`deliver` 只保留给"应用级事件"（生命周期/深链）——广播给所有窗口。
        /// 窗口内事件一律走 `deliverTo`，否则单例 webview 时代的老路径会把消息串窗。
        fn deliver(json: []const u8) void {
            inst.broadcast(json);
        }

        fn emitEvent(name: []const u8, payload: []const u8) void {
            const ev = ipc.encodeEvent(inst.alloc, name, payload) catch return;
            defer inst.alloc.free(ev);
            inst.broadcast(ev);
        }

        /// 只发给指定窗口的事件
        fn emitEventTo(window_id: u32, name: []const u8, payload: []const u8) void {
            const ev = ipc.encodeEvent(inst.alloc, name, payload) catch return;
            defer inst.alloc.free(ev);
            inst.deliverTo(window_id, ev);
        }
    };
}

// ---------------------------------------------------------------------------
// ObjC 消息糖（按参数类型选签名）
// ---------------------------------------------------------------------------
const Id = objc.Id;
const Sel = objc.Sel;
const Point = extern struct { x: f64, y: f64 };
const Size = extern struct { width: f64, height: f64 };
const Rect = extern struct { origin: Point, size: Size };
const Insets = extern struct { top: f64, left: f64, bottom: f64, right: f64 };

/// 类对象是否响应指定 selector（类方法）。
fn classResponds(cls: objc.Class, sel: objc.Sel) bool {
    return objc.msgSend(*const fn (objc.Class, objc.Sel, objc.Sel) callconv(.c) bool)(cls, objc.sel("respondsToSelector:"), sel);
}

fn msg0(comptime R: type, obj: Id, name: [*:0]const u8) R {
    return objc.msgSend(*const fn (Id, Sel) callconv(.c) R)(obj, objc.sel(name));
}

fn msg1(comptime R: type, obj: Id, name: [*:0]const u8, arg: anytype) R {
    return switch (@TypeOf(arg)) {
        Id, ?Id => objc.msgSend(*const fn (Id, Sel, @TypeOf(arg)) callconv(.c) R)(obj, objc.sel(name), arg),
        bool => objc.msgSend(*const fn (Id, Sel, bool) callconv(.c) R)(obj, objc.sel(name), arg),
        c_ulong => objc.msgSend(*const fn (Id, Sel, c_ulong) callconv(.c) R)(obj, objc.sel(name), arg),
        c_long => objc.msgSend(*const fn (Id, Sel, c_long) callconv(.c) R)(obj, objc.sel(name), arg),
        else => @compileError("msg1: unsupported arg type " ++ @typeName(@TypeOf(arg))),
    };
}

fn structMsg(comptime T: type, obj: Id, name: [*:0]const u8) T {
    if (builtin.cpu.arch == .x86_64) {
        var out: T = undefined;
        objc.msgSendStret(*const fn (*T, Id, Sel) callconv(.c) void)(&out, obj, objc.sel(name));
        return out;
    }
    return objc.msgSend(*const fn (Id, Sel) callconv(.c) T)(obj, objc.sel(name));
}

fn imp(comptime f: anytype) *const anyopaque {
    return @ptrCast(f);
}

/// 双写：zilt.log/stderr（本地）+ unified log（CI 断言）。
fn ilog(comptime fmt: []const u8, args: anytype) void {
    var buf: [4096]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, fmt ++ "\n", args) catch return;
    std.debug.print("{s}", .{msg});
    NSLog(objc.nsString(msg.ptr, msg.len));
}

/// NSString → allocator 持有的 UTF-8 切片。
fn nsToUtf8(alloc: std.mem.Allocator, s: Id) ![]u8 {
    const cstr = objc.msgSend(*const fn (Id, Sel) callconv(.c) [*:0]const u8)(s, objc.sel("UTF8String"));
    return alloc.dupe(u8, std.mem.span(cstr));
}

/// 从扁平 JSON 文本里取字段的原始值（字符串去引号；数字/true/false 原样）。
/// 仅用于日志断言，不处理嵌套对象。
fn jsonField(json: []const u8, key: []const u8) []const u8 {
    var needle_buf: [64]u8 = undefined;
    const needle = std.fmt.bufPrint(&needle_buf, "\"{s}\":", .{key}) catch return "";
    const at = std.mem.indexOf(u8, json, needle) orelse return "";
    var start = at + needle.len;
    if (start >= json.len) return "";
    if (json[start] == '"') {
        start += 1;
        var i = start;
        while (i < json.len) : (i += 1) {
            if (json[i] == '\\') {
                i += 1;
                continue;
            }
            if (json[i] == '"') return json[start..i];
        }
        return "";
    }
    // 数组/对象按括号配对扫描，否则会在第一个 ',' 处截断
    // （`winList` 之前只打出 `[{"focused":false`，日志证据不完整）。
    if (json[start] == '[' or json[start] == '{') {
        const open = json[start];
        const close: u8 = if (open == '[') ']' else '}';
        var depth: usize = 0;
        var i = start;
        while (i < json.len) : (i += 1) {
            const c = json[i];
            if (c == '"') {
                i += 1;
                while (i < json.len and json[i] != '"') : (i += 1) {
                    if (json[i] == '\\') i += 1;
                }
                continue;
            }
            if (c == open) depth += 1 else if (c == close) {
                depth -= 1;
                if (depth == 0) return json[start .. i + 1];
            }
        }
        return json[start..];
    }
    var i = start;
    while (i < json.len and json[i] != ',' and json[i] != '}' and json[i] != ' ') : (i += 1) {}
    return json[start..i];
}

fn boolStr(v: bool) []const u8 {
    return if (v) "true" else "false";
}
