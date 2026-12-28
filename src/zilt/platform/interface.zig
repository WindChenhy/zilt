//! 平台后端契约（v0.2.0）。
//!
//! 一个平台后端（`platform/<os>/backend.zig`）必须提供：
//!
//! ```zig
//! pub const platform_name: []const u8;        // 诊断/日志用，如 "windows"
//! pub fn run(comptime config: Config) !void;   // 应用入口（阻塞至退出）
//! ```
//!
//! 并通过 `ipc.Context`（各后端自行构造，Windows 见 `backend.zig::makeContextWith`）
//! 把能力钩子交给平台无关层。**未实现的钩子必须留 null**，调用方依赖固定的降级错误名
//! （见下方 `test "最小 Context 的降级语义稳定"`）——Linux 后端照此实现即可保证
//! 前端拿到的错误与 Windows 一致。
//!
//! 能力矩阵（`windows_capabilities` / `linux_target_capabilities`）是文档的代码化版本：
//! Linux 侧按 `linux_target_capabilities` 逐项打勾，测试保证两项列表自身合法。
const std = @import("std");
const builtin = @import("builtin");

const Config = @import("../config.zig").Config;
const ipc = @import("../ipc.zig");

/// 平台能力标签（用于文档矩阵与可读性；不参与运行时分支）。
pub const Capability = enum {
    // 窗口
    window,
    multi_window,
    window_state,
    window_transparency,
    titlebar_overlay,
    per_window_proxy,
    per_window_user_agent,
    // WebView
    webview_eval,
    devtools,
    downloads,
    data_partition,
    child_webview,
    screenshot,
    cdp,
    find_in_page,
    // 内容与协议
    asset_server,
    custom_protocol,
    csp,
    // IPC
    ipc_events,
    ipc_stream,
    // 安全与数据
    capability_acl,
    fs_scopes,
    fs_watch,
    sql,
    store,
    http,
    websocket,
    // 系统集成
    tray,
    menu,
    notification,
    clipboard,
    drag_drop,
    dialog,
    autostart,
    deep_link,
    single_instance,
    global_hotkey,
    shell,
    sysinfo,
    theme,
    // 分发与工具链
    updater,
    headless,
    mcp,
    webdriver,
    packaging,
    // 平台独占（Linux 不适用）
    taskbar,
    window_material,
    pe_resources,
    authenticode,
    msix,
    // v0.3.2：WebView 数据与协议面
    real_scheme,
    incognito,
    background_throttling,
    profile_settings,
    monitor_current,
    power_events,
    // v0.3.3：窗口体验包 II
    window_mask,
    hide_on_focus_lost,
    window_key_bindings,
    resize_dragging,
    prevent_overflow,
    tray_attach_window,
    // v0.3.6：二进制 IPC（WebView2 SharedBuffer；WebKitGTK 无对等 API）
    binary_ipc,
    // v0.9.0：移动端标记（iOS/Android 共用；桌面清单不登记）。
    mobile,
    // v0.10.3：移动端系统集成（iOS/Android 对等实装后才登记到清单）。
    // L8 契约要求枚举成员必须出现在某个平台清单里。
    share,
    haptics,
    safe_area,
    orientation,
    mobile_lifecycle,
    /// 文档/照片选择（v0.10.3 统一 API：异步 `mobilePick` 事件回传）
    picker,
    /// 移动端 JS 插件宿主（v0.10.6 选型 C：`zilt-mobile-plugin.json` + Blob URL 动态 import，
    /// 经既有 `window.zilt.invoke("<plugin>.<cmd>")` 路由；**无进程隔离**，桌面不登记）
    mobile_plugins,
    /// v0.10.7：移动端单次定位（iOS CLLocationManager / Android LocationManager；
    /// `window.zilt.mobile.location()` → `mobileLocation` 事件）
    geolocation,
    /// v0.10.7：移动端生物识别（iOS LAContext / Android BiometricPrompt；
    /// `mobile.biometric.available()` + `authenticate()` → `mobileBiometric` 事件）
    biometrics,
    /// v0.10.7：原生插件（iOS C 注册表 / Android Kotlin 注册表；
    /// `nativePlugins.list()` + `invoke()` → `nativePluginResult` 事件）
    native_plugins,
    /// v0.11.0：条码/二维码扫描（iOS AVCaptureMetadataOutput / Android CameraX + ML Kit；
    /// `mobile.barcode.scan()` → `mobileBarcode` 事件）
    barcode,
    /// v0.11.0：NFC NDEF 读 / 写（iOS CoreNFC `NFCNDEFReaderSession` / Android `NfcAdapter`
    /// reader mode；`mobile.nfc.read()/write()` → `mobileNfc` 事件；无硬件 → `NfcUnavailable`）
    nfc,
    /// v0.11.1：远程推送（iOS APNs / Android FCM；`mobile.push.register()` →
    /// `pushNotification` 事件；未配置/无权限/模拟器返回明确错误码）
    push,
};

/// Windows 后端当前实现的能力（v0.1.24 实测面）。
pub const windows_capabilities = [_]Capability{
    .window,                .multi_window,       .window_state,          .window_transparency,
    .titlebar_overlay,      .per_window_proxy,   .per_window_user_agent, .webview_eval,
    .devtools,              .downloads,          .data_partition,        .child_webview,
    .screenshot,            .cdp,                .find_in_page,          .asset_server,
    .custom_protocol,       .csp,                .ipc_events,            .ipc_stream,
    .capability_acl,        .fs_scopes,          .fs_watch,              .sql,
    .store,                 .http,               .websocket,             .tray,
    .menu,                  .notification,       .clipboard,             .drag_drop,
    .dialog,                .autostart,          .deep_link,             .single_instance,
    .global_hotkey,         .shell,              .sysinfo,               .theme,
    .updater,               .headless,           .mcp,                   .webdriver,
    .packaging,             .taskbar,            .window_material,       .pe_resources,
    .authenticode,          .msix,               .real_scheme,           .incognito,
    .background_throttling, .profile_settings,   .monitor_current,       .power_events,
    .window_mask,           .hide_on_focus_lost, .window_key_bindings,   .resize_dragging,
    .prevent_overflow,      .tray_attach_window, .binary_ipc,
};

/// Linux 目标能力（v0.2.0–v0.2.9 的验收清单）。
/// 平台独占项（taskbar / mica / PE 资源 / Authenticode / MSIX）刻意不在列表内。
pub const linux_target_capabilities = [_]Capability{
    .window,             .multi_window,          .window_state,     .window_transparency,
    .titlebar_overlay,   .per_window_user_agent, .per_window_proxy, .webview_eval,
    .devtools,           .downloads,             .data_partition,   .child_webview,
    .screenshot,         .find_in_page,          .asset_server,     .custom_protocol,
    .csp,                .ipc_events,            .ipc_stream,       .capability_acl,
    .fs_scopes,          .fs_watch,              .sql,              .store,
    .http,               .websocket,             .tray,             .menu,
    .notification,       .clipboard,             .drag_drop,        .dialog,
    .autostart,          .deep_link,             .single_instance,  .global_hotkey,
    .shell,              .sysinfo,               .theme,            .updater,
    .headless,           .mcp,                   .webdriver,        .packaging,
    .real_scheme,        .incognito,             .monitor_current,  .power_events,
    .window_mask,        .hide_on_focus_lost,    .resize_dragging,  .prevent_overflow,
    // v0.4.3 L6：tray_attach_window 实装（XEmbed 托盘：自建 GtkStatusIcon 左键
    // toggle + gtk_status_icon_get_geometry 定位；SNI：secondary activate 目标项
    // + 指针锚点；FFM 桌面禁用 hideOnFocusLost。GTK4（v0.6.1）：自实现 D-Bus SNI，
    // Activate/SecondaryActivate → 同一 toggle 入口）
    .tray_attach_window,
    // v0.4.0 L8：window_key_bindings 于 v0.3.9 A4L 实装（Linux 清单补齐——
    // 此前清单与实现漂移：有单测有冒烟却未入清单）
    .window_key_bindings,
    // v1.0.1-i：二进制 IPC 帧化通道（ZBF1 帧，32 KiB/帧，fnv1a32 逐帧校验，
    // evaluate 文本通道传输；旧单次 base64 入口保留回退兼容；非零拷贝）
    .binary_ipc,
};

/// iOS 目标能力（v0.9.0 起：单窗口 + WKWebView 资产 + IPC 往返；系统集成逐切片补）。
/// 只登记**已实装**项——与 macOS/Linux 清单同一条纪律（见 v0.4.0 L8 测试）。
pub const ios_capabilities = [_]Capability{
    .window,
    // v0.10.10：UIScene 多窗口——iPad 可 create/close/list；iPhone 系统只允许一个
    // scene，create 如实返回 {id:null}（见 docs/ZILT.md §2.8）
    .multi_window,
    .ipc_events,
    // 资产经 WKURLSchemeHandler 的 zilt://app 服务（无本地端口）
    .asset_server,
    // v0.10.4：ACL 实装（acl_store.Grants + acl.json；此前是空登记——后端 0 处强制）
    .capability_acl,
    // v0.10.4：受限文件访问（fs_shared.runOp；仅 appData/appConfig/appCache/temp，
    // 集合外 scope → ScopeUnavailable；watch/stream 未实装 → 不登记 .fs_watch）
    .fs_scopes,
    // v0.10.5：HTTP（NSURLSession + delegate → httpResponse/httpChunk/
    // httpUploadProgress）。边界：insecure_tls 不支持（InsecureTlsUnsupported）、
    // follow_redirects=false 不支持（FollowRedirectsUnsupported，需 block 回调）、
    // upload_resumable 不做、ATS 拦截（-1022）事后映射为 CleartextNotAllowed。
    .http,
    // v0.12.0：SQL（系统 SQLite 静态链接；与桌面 sqlite_ffi 同一契约）
    .sql,
    // v0.12.1：WebSocket（NSURLSessionWebSocketTask；Swift 桥）
    .websocket,
    // v0.10.3：与 Android 对齐的系统集成
    .store,
    .notification,
    .clipboard,
    .deep_link,
    .sysinfo,
    .share,
    .haptics,
    .picker,
    // v0.10.7：单次定位（CLLocationManager / LocationManager）
    .geolocation,
    // v0.10.7：生物识别（LAContext / BiometricPrompt）
    .biometrics,
    // v0.10.7：原生插件（C/Kotlin 注册表）
    .native_plugins,
    // v0.11.0：条码扫描（AVCaptureMetadataOutput）+ NFC NDEF（CoreNFC）
    .barcode,
    .nfc,
    // v0.11.1：远程推送（APNs）
    .push,
    .safe_area,
    .orientation,
    .mobile_lifecycle,
    // 移动端标记：首版只支持首窗口，无 MCP/无 headless
    .mobile,
    // v0.10.6：JS 插件宿主（`zilt-mobile-plugin.json` 清单 + 启动脚本注入；
    // 能力面由清单声明、ACL 由 acl_store 强制；无进程隔离，如实标注）
    .mobile_plugins,
    // v1.0.1-e：窗口数据分区（window.create({partition}) → WKWebsiteDataStore
    // dataStoreForIdentifier:；clearStorage({partition}) 删除持久化存储）
    .data_partition,
    // v1.0.1-e：无痕窗口（window.create({incognito}) → nonPersistentDataStore）
    .incognito,
};

/// Android 目标能力（v0.10.0 起：JNI + WebViewAssetLoader + IPC；
/// 系统集成在 0.10.2/0.10.3 补齐——与 iOS 清单逐项对齐）。
pub const android_capabilities = [_]Capability{
    .window,
    // v0.10.8：多 Activity 窗口（standard + documentLaunchMode=always，独立 taskAffinity）
    .multi_window,
    .ipc_events,
    // 资产经 WebViewAssetLoader 的 https://zilt.app 服务（无本地端口）
    .asset_server,
    // v0.10.4：ACL 实装（acl_store.Grants + acl.json；此前是空登记——后端 0 处强制）
    .capability_acl,
    // v0.10.4：受限文件访问（fs_shared.runOp；仅 appData/appConfig/appCache/temp，
    // 集合外 scope → ScopeUnavailable；SAF 是 content:// URI，无路径模型；watch/stream 未实装）
    .fs_scopes,
    // v0.10.5：HTTP（JNI → Kotlin OkHttp 异步；结果回传 httpResponse/httpChunk/
    // httpUploadProgress）。边界：insecure_tls 不支持（InsecureTlsUnsupported）、
    // upload_resumable 不做、明文 http 先问 NetworkSecurityPolicy（不允许 →
    // CleartextNotAllowed）、timeout_ms 经 OkHttp callTimeout 强制。
    .http,
    // v0.12.0：SQL（JNI → Kotlin SQLiteDatabase；与桌面同一契约）
    .sql,
    // v0.12.1：WebSocket（OkHttp WebSocket；JNI 回调 → wsEvent）
    .websocket,
    .store,
    .notification,
    .clipboard,
    .deep_link,
    .sysinfo,
    .share,
    .haptics,
    .picker,
    // v0.10.7：单次定位（CLLocationManager / LocationManager）
    .geolocation,
    // v0.10.7：生物识别（LAContext / BiometricPrompt）
    .biometrics,
    // v0.10.7：原生插件（C/Kotlin 注册表）
    .native_plugins,
    // v0.11.0：条码扫描（CameraX + ML Kit bundled）+ NFC NDEF（NfcAdapter reader mode）
    .barcode,
    .nfc,
    // v0.11.1：远程推送（FCM）
    .push,
    .safe_area,
    .orientation,
    .mobile_lifecycle,
    .mobile,
    // v0.10.6：JS 插件宿主（`zilt-mobile-plugin.json` 清单 + 启动脚本注入；
    // 能力面由清单声明、ACL 由 acl_store 强制；无进程隔离，如实标注）
    .mobile_plugins,
};

/// macOS 目标能力（v0.4.4 起：窗口 + WKWebView 资产 + IPC 往返；v0.10.4 清单审计补登）。
/// 只登记**已实装**项——清单与实现漂移是本文件 v0.4.0 L8 专门防的形态。
/// v0.10.4 审计：逐项核对 `platform/macos/backend.zig` 后补登此前「实现有、清单无」的
/// 11 项（多窗口/窗口状态查询/透明/覆盖式标题栏/每窗 UA/开发工具/下载/托盘/菜单/
/// 通知/剪贴板/对话框/深链/全局热键/拖入/无头模式/打包）。**只登记有实现证据的项**；
/// 部分覆盖或存疑项刻意不登记，见下方「刻意不登记」说明。
pub const macos_target_capabilities = [_]Capability{
    .window,
    .ipc_events,
    // 资产经 WKURLSchemeHandler 的 zilt:// scheme 服务（与 Linux 同名）
    .asset_server,
    // v0.5.6：KV 存储（appData/store.json + Keychain 加密；system_fn 接 .store）
    .store,
    // v0.5.7：更新器（ed25519 核心复用 + .app 束整树 staging；system_fn 接 .updater）
    .updater,
    // v0.5.8：系统信息（sysctl + NSScreen + IOKit；system_fn 接 .info / .cursor_position）
    .sysinfo,
    .monitor_current,
    // v0.5.8：Shell（NSWorkspace openURL / Finder 选中）
    .shell,
    // v0.5.8：电源/会话事件（NSWorkspace 通知；对齐 Linux 载荷 null）
    .power_events,
    // v0.5.8：系统明暗切换 → themeChanged（NSDistributedNotificationCenter；此前仅冒烟轮询）
    .theme,
    // v0.5.4：单实例（flock）；v0.5.8 锁移到应用数据目录并先于菜单/托盘获取
    .single_instance,

    // ---- v0.10.4 清单审计补登（逐项有 backend.zig 实现证据） ----
    // v0.4.5：多窗口（spawnWindowEntry + newNSWindow + per-window webviewFor）
    .multi_window,
    // v0.4.5：窗口状态查询（windowQueryEntry；字段名与 Windows/Linux 对齐）
    .window_state,
    // v0.4.5：窗口透明（config.transparent → setOpaque:NO + 透明背景）
    .window_transparency,
    // v0.4.5：覆盖式标题栏（config.titlebar_overlay → setTitlebarAppearsTransparent:）
    .titlebar_overlay,
    // v0.4.8：每窗 UA（webviewRequest .set_user_agent → setCustomUserAgent:）
    .per_window_user_agent,
    // v0.4.8：开发工具（.devtools open/close/state → setInspectable:）
    .devtools,
    // v0.4.8：下载（WKDownload delegate + .cancel_download + downloads 记录表）
    .downloads,
    // v0.4.6：托盘（NSStatusItem + config.tray.menu + 插件 .tray 条目）
    .tray,
    // v0.4.6：菜单（NSMenu 主菜单 + config.menu + 插件 .app 条目）
    .menu,
    // v0.4.7：通知（notifyEntry → UNUserNotificationCenter）
    .notification,
    // v0.4.7：剪贴板（clipboardWrite/Read；NSPasteboard 文本面）
    .clipboard,
    // v0.4.7：原生对话框（NSAlert / NSOpenPanel / NSSavePanel）
    .dialog,
    // v0.4.9：深链（matchUrl + config.deep_link scheme 匹配 + 冷启动分发）
    .deep_link,
    // v1.0.1-d：开机自启（LaunchAgent plist：~/Library/LaunchAgents/<app_id>.plist）
    .autostart,
    // v1.0.1-d：窗口级按键绑定（ZiltWindow 子类 keyDown:/performKeyEquivalent: →
    // windowKeyBinding 事件；window.create({keyBindings})）
    .window_key_bindings,
    // v1.0.1-d：从边缘拖拽缩放（主线程 nextEventMatchingMask 鼠标跟踪循环）
    .resize_dragging,
    // v1.0.1-d：prevent_overflow（窗口 move/resize 后夹回 NSScreen.visibleFrame）
    .prevent_overflow,
    // v1.0.1-d：hide_on_focus_lost（windowDidResignKey → orderOut:）
    .hide_on_focus_lost,
    // v0.5.0：全局热键（InstallEventHandler + Carbon RegisterEventHotKey）
    .global_hotkey,
    // v0.4.8：拖放（registerForDraggedTypes + onPerformDrag → filesDropped 事件）
    .drag_drop,
    // v0.8.4：无头/server 模式（ZILT_HEADLESS=1 → 复用 windows/headless.zig 同一实现）
    .headless,
    // v0.5.3：打包（pack_macos.zig：.app + DMG 脚本 + codesign/公证/Universal/MAS）
    .packaging,
    // v0.10.4：运行时授权（acl_store.Grants + acl.json；system_fn 接 .acl）
    .capability_acl,
    // v0.10.4：受限文件访问（fs_shared.runOp；system_fn 接 .fs；桌面 scope 全集，
    // 非 app 私有 scope 由 aclAllowed 把关）。watch/stream 未实装 → 不登记 .fs_watch
    .fs_scopes,
    // v0.10.5：HTTP（std.http.Client + 后台线程 + httpResponse/httpChunk 事件；
    // system_fn 接 .http，ACL 走 aclAllowed("http", url)）。
    // 边界：insecure_tls 不支持（InsecureTlsUnsupported）、timeout_ms 未强制、
    // upload_resumable 不做（UploadResumableNotAvailable）、代理只认显式 proxy 与
    // `*_proxy` 环境变量（不读 macOS 系统代理设置）。详见 backend.zig 的 runHttpOp 注释。
    .http,
    // v0.10.6：SQL（系统自带 libsqlite3 动态加载；与 Linux 共用 sqlite_ffi.zig，
    // system_fn 接 .sql；库缺失 → SqliteFailed，不静默降级）
    .sql,
    // v0.10.6：窗口快照（webview.cdp('Page.captureScreenshot') 子集；
    // 走 AppKit cacheDisplayInRect:toBitmapImageRep: —— 无 block 回调，见 capturePng 注释）
    .screenshot,
    // v0.10.6：页内查找（runtime JS 的 window.find，引擎侧实现，无需后端分支）
    .find_in_page,
    // v0.10.6：目录监视（kqueue EVFILT_VNODE + 目录 diff；事件 fsEvent{id,action,path}，
    // 不产生 renamed_*——kqueue 不区分 rename 与 delete+create）
    .fs_watch,
    // v0.10.6：WebSocket（std.http.Client 的 TLS 流 + ws.zig 协议层；
    // 事件 wsEvent{id,kind,data,binary,code,err}；insecure_tls 不支持，无分片/压缩）
    .websocket,
    // v0.10.7：window.zilt.eval（`__zilt.eval` 的 eval_async_fn）。WKWebView 的
    // completionHandler 是 block ABI，本项目不引入 block——脚本包一层后经
    // postMessage 回传 __zilt.macosEvalResult，再唤醒 completion。
    .webview_eval,
    // v0.10.7：CSP / security.headers（NSHTTPURLResponse headerFields；资产与
    // 自定义协议响应统一带）
    .csp,
    // v0.10.7：自定义协议（Config.protocols → setURLSchemeHandler:forURLScheme:）。
    // 边界：WKURLSchemeTask 不暴露请求体 → body 恒 null（GET 语义；POST 不支持）
    .custom_protocol,
    // v0.10.7：无痕（WKWebsiteDataStore.nonPersistentDataStore；关闭即消失）
    .incognito,
    // v0.10.7：IPC 流式 channel（ctx.channelSend → __zilt.channel；冒烟 chOk）
    .ipc_stream,
    // ---- v1.0.1-e：macOS 平台一致性 II（桌面项补齐 + WebView profile） ----
    // v1.0.1-e：数据分区（webviews.create({partition})/window.create({partition}) →
    // WKWebsiteDataStore dataStoreForIdentifier: 独立持久化存储；clearStorage({partition}) 删除）
    .data_partition,
    // v1.0.1-e：子 WebView（webviews.*：create/remove/navigate/setBounds/focus/list/eval/
    // reparent/setUserAgent/setBrowserAccelerators；cdp 未支持返回 NotSupported）
    .child_webview,
    // v1.0.1-e：窗口形状 mask（mask PNG → CALayer alpha mask 渲染裁剪；命中区仍为矩形）
    .window_mask,
    // v1.0.1-e：托盘挂窗（config.tray.attach_window：左键 toggle 附着窗口、右键弹菜单）
    .tray_attach_window,
    // v1.0.1-i：二进制 IPC 帧化通道（ZBF1 帧 evaluate 传输；非零拷贝，旧 base64 回退保留）
    .binary_ipc,
};

// ---- macOS 刻意不登记项（v0.10.4 审计结论；避免「清单有、实现无」的反向漂移） ----
//
// * `.window_material`：macOS 走 `config.vibrancy`（NSVisualEffectView，sidebar/hud/window），
//   与 Windows 的 `window_material`（Mica/Acrylic）不是同一能力枚举；不混用。
// * 仍不登记：`.cdp` / `.mcp` / `.webdriver` /
//   `.real_scheme` / `.background_throttling` / `.profile_settings`：
//   backend.zig 无对应实现（system_fn 接 .store/.updater/.info/.cursor_position/.shell/
//   .acl/.fs/.http；其余请求降级为 SystemNotAvailable / NotAvailable）。`.mcp` 需经
//   `.headless` 复用同一实现，单独不登记。
//   `.fs_watch` 的 renamed_* 在 v1.0.1-d 起通过同批 diff 的 inode 配对补齐；
//   `.read_stream` 仍返回
//   FsStreamNotAvailable（不做假实现）。
//   v1.0.1-e 起 `.data_partition` / `.child_webview` / `.window_mask` /
//   `.tray_attach_window` 已实装并登记；子 webview 的 `.cdp` 仍返回 NotSupported
//   （与 Linux 同），`.child_webview` 登记口径为能力可用、cdp 子面由文档与错误码承担；
//   v1.0.1-i 起 `.binary_ipc` 以帧化 evaluate 通道实装并登记（非零拷贝，见
//   `src/zilt/binary_frame.zig`）。`.per_window_proxy` 仍不登记：WebKit 的
//   `WKWebsiteDataStore.proxyConfigurations` 是 Swift overlay API
//   （Network.ProxyConfiguration，无 ObjC 构造类，1.0.1-e macOS 15 runner 实测），
//   `window.create({proxy})` 只提供独立 WKWebsiteDataStore（profile 隔离），代理不生效。
//   v1.0.1-d 起 `.autostart` / `.window_key_bindings` / `.resize_dragging` /
//   `.prevent_overflow` / `.hide_on_focus_lost` 已实装并登记，`.fs_watch` 补齐
//   `renamed_old` / `renamed_new`（inode 配对）；
//   v0.10.4 起 `.capability_acl` / `.fs_scopes` 已实装并登记（见上方清单）；
//   v0.10.5 起 `.http` 已实装；v0.10.6 起 `.sql` / `.screenshot` / `.find_in_page` /
//   `.fs_watch` / `.websocket` 已实装；v0.10.7 起 `.webview_eval` / `.csp` /
//   `.custom_protocol` / `.incognito` / `.ipc_stream` 已实装。
//
// 部分覆盖但**已登记**的项（登记口径 = 能力可用，差异由文档/降级错误承担）：
// * `.clipboard`：仅文本面（clipboard_write_fn/read_fn）；多格式
//   （clipboard_read_data_fn/write_data_fn）未接线 → 前端拿 ClipboardNotAvailable。
// * `.dialog`：message_box / open_file / save_file / pick_folder / pick_files 已实装；
//   pick_color / pick_font 返回 DialogNotAvailable。
// * `.drag_drop`：拖入（filesDropped + dragOver 事件）已实装；拖出（start_drag_fn）未接线
//   → ctx.startDrag 返回 DragNotAvailable。
// * `.window_state`：查询（window_query_fn）与持久化（saveWindowState/loadWindowState）
//   均已实装；`system_fn .window_state` 仍走查询，不等同 Linux 的 window_state.zig。
// * `.notification`：notify_fn 已实装；notification_show_fn/update/status（Toast 交互/进度/
//   分组/状态查询）未接线。

/// 编译期校验后端契约（`platform/mod.zig` 在本平台后端上调用一次）。
pub fn assertBackend(comptime B: type) void {
    if (!@hasDecl(B, "platform_name")) @compileError("平台后端缺少 `pub const platform_name: []const u8`");
    if (!@hasDecl(B, "run")) @compileError("平台后端缺少 `pub fn run(comptime config: Config) !void`");

    const Run = @TypeOf(B.run);
    switch (@typeInfo(Run)) {
        .@"fn" => |f| {
            // Zig 0.17：函数类型信息用 param_types（0.13 的 params 已移除）
            if (f.param_types.len != 1) @compileError("平台后端 run 必须只接受一个参数（comptime Config）");
            const ret = f.return_type orelse @compileError("平台后端 run 返回类型必须是 !void");
            switch (@typeInfo(ret)) {
                .error_union => |eu| if (eu.payload != void) @compileError("平台后端 run 必须返回 !void"),
                else => @compileError("平台后端 run 必须返回 !void"),
            }
        },
        else => @compileError("平台后端的 run 必须是函数"),
    }
}

const testing = std.testing;

fn noEmit(_: *anyopaque, _: u32, _: []const u8) void {}
fn noQuit(_: *anyopaque, _: u8) void {}

// 用「只有必需字段」的 Context 验证降级语义：Linux 后端未实现的钩子留 null 时，
// 前端必须拿到与 Windows 相同的错误名。
test "v0.2.0: 最小 Context 的降级语义稳定" {
    var dummy: u8 = 0;
    const ctx = ipc.Context{
        .allocator = testing.allocator,
        .msg_allocator = testing.allocator,
        .backend = @ptrCast(&dummy),
        .emit_fn = noEmit,
        .quit_fn = noQuit,
    };

    try testing.expectError(error.WebViewNotAvailable, ctx.webviewRequest(.reload));
    try testing.expectError(error.ClipboardNotAvailable, ctx.clipboardRead(.text));
    try testing.expectError(error.NotificationNotAvailable, ctx.notificationShow(.{ .title = "t", .body = "b" }));
    try testing.expectError(error.DialogNotAvailable, ctx.messageBox(.{ .text = "x" }));
    try testing.expectError(error.SystemNotAvailable, ctx.systemRequest(.{ .info = .os }));
    try testing.expectError(error.DragNotAvailable, ctx.startDrag(&.{}));
}

test "v0.2.0: 能力矩阵自身合法（无重复、覆盖核心项）" {
    const check = struct {
        fn unique(list: []const Capability) !void {
            for (list, 0..) |item, i| {
                for (list[i + 1 ..]) |other| {
                    if (item == other) return error.DuplicateCapability;
                }
            }
        }
        fn contains(list: []const Capability, cap: Capability) bool {
            for (list) |item| if (item == cap) return true;
            return false;
        }
    };

    try check.unique(&windows_capabilities);
    try check.unique(&linux_target_capabilities);
    try check.unique(&macos_target_capabilities);
    try check.unique(&ios_capabilities);
    try check.unique(&android_capabilities);

    // v0.10.4：两端移动能力矩阵必须对齐（除平台独占项外）。
    // v0.10.5：`.http` 曾因分阶段实施（Android 先、iOS 后）临时允许单边缺失；
    // 阶段 3 完成后两端都已实装，此处恢复严格对称——任何一端摘掉 `.http`
    // 都会被本契约抓到。
    // v1.0.1-e：平台独占例外仅限有实现边界依据的项——
    //   `.data_partition` / `.incognito`：iOS 走 WKWebsiteDataStore
    //   （dataStoreForIdentifier: / nonPersistentDataStore）；Android WebView 的
    //   数据目录是进程级（setDataDirectorySuffix 必须在建 WebView 前、不能按窗口），
    //   也无单 WebView 无痕 API，故 Android 不登记（clearStorage 全量清理仍可用）。
    const platform_specific = [_]Capability{ .data_partition, .incognito };
    const skip = struct {
        fn is(list: []const Capability, cap: Capability) bool {
            for (list) |it| if (it == cap) return true;
            return false;
        }
    }.is;
    for (ios_capabilities) |cap| {
        if (skip(&platform_specific, cap)) continue;
        if (!check.contains(&android_capabilities, cap)) {
            std.debug.print("v0.10.4 能力矩阵漂移: iOS 有 {s}，Android 缺失\n", .{@tagName(cap)});
            return error.MobileCapabilityDrift;
        }
    }
    for (android_capabilities) |cap| {
        if (skip(&platform_specific, cap)) continue;
        if (!check.contains(&ios_capabilities, cap)) {
            std.debug.print("v0.10.4 能力矩阵漂移: Android 有 {s}，iOS 缺失\n", .{@tagName(cap)});
            return error.MobileCapabilityDrift;
        }
    }

    // 核心项：两平台都必须有（Linux 目标集缺任一即说明规划漏项）
    const core = [_]Capability{ .window, .ipc_events, .asset_server, .capability_acl, .sql, .http, .single_instance };
    for (core) |cap| {
        try testing.expect(check.contains(&windows_capabilities, cap));
        try testing.expect(check.contains(&linux_target_capabilities, cap));
    }

    // 平台独占项不得出现在 Linux 目标里
    const windows_only = [_]Capability{ .taskbar, .window_material, .pe_resources, .authenticode, .msix };
    for (windows_only) |cap| {
        try testing.expect(!check.contains(&linux_target_capabilities, cap));
    }
}

// v0.4.0 L8：清单 ⊆ 枚举全覆盖契约——Capability 枚举每个成员必须至少出现在
// 一个平台清单里（防「实现完成但清单漏项」的漂移复发——window_key_bindings
// 即此形态：v0.3.9 实装 + 单测 + 冒烟，清单漏了 5 个版本）。
// v0.10.4：此前本契约只查 Windows/Linux/iOS/Android，**漏了 macOS**——
// 这正是 macOS 清单能漂移 11 项直到 v0.10.4 才被审计出来的根因。补入 macOS。
test "v0.4.0 L8: 能力清单覆盖全部枚举成员（防漂移契约）" {
    const check = struct {
        fn contains(list: []const Capability, cap: Capability) bool {
            for (list) |item| {
                if (item == cap) return true;
            }
            return false;
        }
    };
    inline for (@typeInfo(Capability).@"enum".field_names) |name| {
        const cap: Capability = @field(Capability, name);
        const in_win = check.contains(&windows_capabilities, cap);
        const in_linux = check.contains(&linux_target_capabilities, cap);
        const in_macos = check.contains(&macos_target_capabilities, cap);
        const in_ios = check.contains(&ios_capabilities, cap);
        const in_android = check.contains(&android_capabilities, cap);
        if (!in_win and !in_linux and !in_macos and !in_ios and !in_android) {
            std.debug.print("L8 drift: capability '{s}' implemented (enum member) but in NO platform list\n", .{name});
            return error.CapabilityListDrift;
        }
    }
}

// v0.10.4：macOS 清单防漂移契约（双向）。
// 正向：v0.10.4 审计确证的已实装项不得再从清单里消失（防「实现有、清单无」复发）。
// 反向：backend.zig 无实现证据的项不得登记（防「清单有、实现无」的反向漂移）。
test "v0.10.4: macOS 清单与实现一致（双向防漂移）" {
    const check = struct {
        fn contains(list: []const Capability, cap: Capability) bool {
            for (list) |item| {
                if (item == cap) return true;
            }
            return false;
        }
    };

    // 正向：这些能力在 macos/backend.zig 有实现证据，清单必须登记。
    const must_have = [_]Capability{
        .window,          .multi_window,   .window_state,   .window_transparency,
        .titlebar_overlay, .per_window_user_agent, .devtools, .downloads,
        .asset_server,    .ipc_events,     .store,          .updater,
        .sysinfo,         .monitor_current, .shell,         .power_events,
        .theme,           .single_instance, .tray,          .menu,
        .notification,    .clipboard,      .dialog,         .deep_link,
        .global_hotkey,   .drag_drop,      .headless,       .packaging,
        // v0.10.4 新增实装：ACL + 受限文件访问（system_fn 接 .acl / .fs）
        .capability_acl,  .fs_scopes,
        // v0.10.5 新增实装：HTTP（system_fn 接 .http；std.http.Client + 后台线程）
        .http,
        // v0.10.6 新增实装：SQL（sqlite_ffi）/ 快照（AppKit 无 block）/ 页内查找（runtime JS）
        // 与 fs_watch（kqueue + diff）/ websocket（std TLS + ws.zig）
        .sql,             .screenshot,     .find_in_page,  .fs_watch,      .websocket,
        // v0.10.7：window.zilt.eval（eval_async_fn + postMessage 回包）
        .webview_eval,
        // v0.10.7：CSP / 自定义协议 / 无痕 / IPC channel
        .csp,             .custom_protocol, .incognito, .ipc_stream,
        // v1.0.1-d：LaunchAgent 自启 / 窗口按键绑定 / 边拖拽缩放 / 防溢出 / 失焦隐藏
        .autostart,       .window_key_bindings, .resize_dragging, .prevent_overflow,
        .hide_on_focus_lost,
        // v1.0.1-e：数据分区 / 子 WebView / 窗口 mask / 托盘挂窗
        .data_partition, .child_webview, .window_mask, .tray_attach_window,
        // v1.0.1-i：二进制 IPC 帧化通道（ZBF1 + evaluate）
        .binary_ipc,
    };
    for (must_have) |cap| {
        if (!check.contains(&macos_target_capabilities, cap)) {
            std.debug.print("v0.10.4 macOS 漂移: '{s}' 已实装但未登记\n", .{@tagName(cap)});
            return error.MacosCapabilityMissing;
        }
    }

    // 反向：这些能力 macOS 无实现证据（system_fn 接 store/updater/info/
    // cursor_position/shell/acl/fs/http；其余降级为 SystemNotAvailable / NotAvailable），
    // 登记即为反向漂移。新增实装时同步从本列表移除并登记到清单。
    const must_not_have = [_]Capability{
        // `.per_window_proxy`：WebKit proxyConfigurations 仅 Swift overlay 暴露，无 ObjC 入口
        .per_window_proxy,    .cdp,
        .mcp,                 .webdriver,          .real_scheme,        .background_throttling,
        .profile_settings,
        .window_material,     .taskbar,            .pe_resources,       .authenticode,
        .msix,
    };
    for (must_not_have) |cap| {
        if (check.contains(&macos_target_capabilities, cap)) {
            std.debug.print("v0.10.4 macOS 反向漂移: '{s}' 无实现证据却已登记\n", .{@tagName(cap)});
            return error.MacosCapabilityOverclaimed;
        }
    }
}

// v0.10.4：移动端清单防漂移契约（双向）。
//
// 背景：`.capability_acl` 长期登记在 ios/android 清单里，但两个后端**零处** ACL 强制
// ——「清单有、实现无」的反向漂移，且被当成移动端相对优势写进差距报告。v0.10.4 补齐
// ACL + fs 实装后，本契约把两端清单钉在实现上：
//   正向：已实装项不得从清单消失；
//   反向：无实现证据的项不得登记（尤其 `.dialog`——移动端 picker 是**异步**
//   `mobilePick` 事件，而 `dialog_fn` 是同步模态契约，无法桥接，见下）。
test "v0.10.4: 移动端清单与实现一致（双向防漂移）" {
    const check = struct {
        fn contains(list: []const Capability, cap: Capability) bool {
            for (list) |item| {
                if (item == cap) return true;
            }
            return false;
        }
    };

    const must_have = [_]Capability{
        .window,        .ipc_events,  .asset_server, .capability_acl,
        .fs_scopes,     .store,       .notification, .clipboard,
        .deep_link,     .sysinfo,     .share,        .haptics,
        .picker,        .safe_area,   .orientation,  .mobile_lifecycle, .mobile_plugins,
        .mobile,        .geolocation,   .biometrics,   .native_plugins,
        // v0.10.10：移动端多窗口（Android 多 Activity；iOS UIScene，iPad 才有多 scene）
        .multi_window,
        // v0.11.0：条码扫描（CameraX+ML Kit / AVCaptureMetadataOutput）与 NFC NDEF 读写
        .barcode,
        .nfc,
        // v0.11.1：远程推送（APNs / FCM）
        .push,
        // v0.12.0：移动端 SQL（iOS 系统 SQLite / Android SQLiteDatabase）
        .sql,
        // v0.12.1：移动端 WebSocket（iOS NSURLSessionWebSocketTask / Android OkHttp）
        .websocket,
    };
    // 移动端无实现证据的项。注意 `.dialog` 刻意不在清单里：picker 走异步
    // `mobilePick` 事件（`window.zilt.mobile.pick` 返回 Promise），而 `dialog_fn`
    // 是同步模态契约（返回 DialogResponse）——阻塞 UI 线程等 delegate 会死锁，
    // 因此不桥接、不登记，文件选择用 `window.zilt.mobile.pick`。
    // v0.12.2 的异步消息对话框（`window.zilt.mobile.dialog.message/confirm/ask`，
    // `mobileDialog` 事件）同样不登记 `.dialog`：桌面同步语义不反向下沉。
    const must_not_have = [_]Capability{
        .dialog,           .fs_watch,
        .tray,             .menu,              .global_hotkey,
        .drag_drop,        .updater,           .headless,          .mcp,
        .webdriver,        .autostart,         .taskbar,           .window_material,
        .msix,             .authenticode,      .pe_resources,
    };

    // v0.10.5：`.http` 两端均已实装（Android 阶段 2：JNI + OkHttp；iOS 阶段 3：
    // NSURLSession + delegate）。按平台的附加表保留为空——两端对称后不再需要例外，
    // 一旦某端退化（能力被摘），把对应项填进 extra_not_have 即可被契约抓到。
    const Platform = struct {
        name: []const u8,
        list: []const Capability,
        extra_have: []const Capability,
        extra_not_have: []const Capability,
    };
    const platforms = [_]Platform{
        .{
            .name = "iOS",
            .list = &ios_capabilities,
            // v1.0.1-e：窗口数据分区 / 无痕（window.create({partition|incognito}) →
            // WKWebsiteDataStore；clearStorage({partition}) 删除）；Android 尚未实装
            .extra_have = &.{ .http, .data_partition, .incognito },
            .extra_not_have = &.{},
        },
        .{
            .name = "Android",
            .list = &android_capabilities,
            .extra_have = &.{.http},
            .extra_not_have = &.{},
        },
    };

    for (platforms) |p| {
        for (must_have) |cap| {
            if (!check.contains(p.list, cap)) {
                std.debug.print("v0.10.4 {s} 漂移: '{s}' 已实装但未登记\n", .{ p.name, @tagName(cap) });
                return error.MobileCapabilityMissing;
            }
        }
        for (p.extra_have) |cap| {
            if (!check.contains(p.list, cap)) {
                std.debug.print("v0.10.5 {s} 漂移: '{s}' 已实装但未登记\n", .{ p.name, @tagName(cap) });
                return error.MobileCapabilityMissing;
            }
        }
        for (must_not_have) |cap| {
            if (check.contains(p.list, cap)) {
                std.debug.print("v0.10.4 {s} 反向漂移: '{s}' 无实现证据却已登记\n", .{ p.name, @tagName(cap) });
                return error.MobileCapabilityOverclaimed;
            }
        }
        for (p.extra_not_have) |cap| {
            if (check.contains(p.list, cap)) {
                std.debug.print("v0.10.5 {s} 反向漂移: '{s}' 无实现证据却已登记\n", .{ p.name, @tagName(cap) });
                return error.MobileCapabilityOverclaimed;
            }
        }
    }
}

// v0.10.4：移动端 fs scope 边界契约——两端必须只暴露 app 私有目录 + temp。
// 越界即视为把 Android SAF 的 content:// URI 当路径用（无路径模型），或让移动端
// 声称能直接读写用户目录（与 picker 语义重叠且无授权模型）。
test "v0.10.4: 移动端 fs 只暴露 app 私有 scope" {
    const fs_shared = @import("../fs_shared.zig");
    const expected = [_]fs_shared.fs_api.Scope{ .app_data, .app_config, .app_cache, .temp };
    try std.testing.expectEqual(expected.len, fs_shared.mobile_scopes.len);
    for (expected) |sc| {
        var found = false;
        for (fs_shared.mobile_scopes) |got| {
            if (got == sc) found = true;
        }
        if (!found) {
            std.debug.print("v0.10.4 移动端 fs 边界漂移: 缺少 scope '{s}'\n", .{sc.name()});
            return error.MobileScopeMissing;
        }
    }
    // 用户目录一律不得出现在移动端集合里
    const forbidden = [_]fs_shared.fs_api.Scope{ .home, .desktop, .documents, .downloads, .pictures, .videos, .exe };
    for (forbidden) |sc| {
        for (fs_shared.mobile_scopes) |got| {
            if (got == sc) {
                std.debug.print("v0.10.4 移动端 fs 边界漂移: '{s}' 不应暴露（无路径模型）\n", .{sc.name()});
                return error.MobileScopeOverclaimed;
            }
        }
    }
}
