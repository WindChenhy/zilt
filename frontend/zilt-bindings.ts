// 由 Zilt 自动生成（Zig comptime 反射）—— DO NOT EDIT.
// 重新生成：zig build gen

export type ZiltErrorCode = string;

export class ZiltCommandError<Code extends ZiltErrorCode = ZiltErrorCode> extends Error {
  readonly command: string;
  readonly code: Code;
  constructor(command: string, code: Code) {
    super(`${command}: ${code}`);
    this.name = "ZiltCommandError";
    this.command = command;
    this.code = code;
  }
}

function __ziltErrorCode(e: unknown): ZiltErrorCode {
  if (e instanceof Error) return e.message || "UnknownError";
  if (typeof e === "string") return e;
  return "UnknownError";
}

// ---- v0.6.2 WML：声明式 HTML 绑定（opt-in；规格见 docs/WML.md）----
// 属性值 → 窗口动作。`unmaximize` 归一到 restore，`unfullscreen` 归一到
// fullscreen(false)，与 Wails WML 的动作名对齐而不用重复枚举。
export type ZiltWmlWindowAction =
  | "close"
  | "minimize"
  | "maximize"
  | "unmaximize"
  | "restore"
  | "toggleMaximize"
  | "fullscreen"
  | "unfullscreen"
  | "center"
  | "hide"
  | "show"
  | "focus";

// data-zilt-event 发出的载荷（checked 仅表单控件存在）
export interface ZiltWmlEventDetail {
  id: string | null;
  value: string | null;
  checked?: boolean;
}

export interface ZiltWmlApi {
  readonly enabled: boolean;
  /** 挂载委托监听；返回当前命中 data-zilt-* 触发器的元素数（重复调用返回 0） */
  enable(): number;
  /** API 对齐 Wails WML；委托分发下通常不需要，动态 DOM 也会自动命中 */
  reload(): number;
  disable(): void;
}

export interface PluginSettings {
  schema: Record<string, unknown>;
  values: Record<string, unknown>;
}

export interface ZiltCommandParamMeta {
  name: string;
  type: string;
  optional: boolean;
}

export interface ZiltCommandMeta {
  name: string;
  argsType: string;
  result: string;
  error: string;
  params: ZiltCommandParamMeta[];
}

export interface ZiltEventMeta {
  name: string;
  payload: string;
}

export interface ZiltCommandMetadata {
  commands: ZiltCommandMeta[];
  events: ZiltEventMeta[];
}

export interface ZiltGlobal {
  invoke<K extends keyof ZiltCommandMap>(method: K, args?: ZiltCommandMap[K]["args"]): Promise<ZiltCommandMap[K]["result"]>;
  invoke(method: string, args?: unknown): Promise<unknown>;
  emit<K extends keyof ZiltEventPayloads>(name: K, payload: ZiltEventPayloads[K]): void;
  emit(name: string, payload?: unknown): void;
  on<K extends keyof ZiltEventPayloads>(name: K, cb: (payload: ZiltEventPayloads[K]) => void): void;
  on(name: string, cb: (payload: any) => void): void;
  version: string;
  commands: {
    /** v0.11.5：运行时命令/事件元数据（与 TS codegen 同源） */
    metadata(): Promise<ZiltCommandMetadata>;
  };
  wml: ZiltWmlApi;
  plugins: {
    status(): Promise<Array<Record<string, unknown>>>;
    restart(name: string): Promise<boolean>;
    settings(name: string): Promise<PluginSettings>;
    setSetting(name: string, key: string, value: unknown): Promise<unknown>;
    permissions: {
      list(): Promise<unknown>;
      respond(id: number, allow: boolean, opts?: { remember?: boolean }): Promise<boolean>;
      grant(plugin: string, kind: string, pattern: string): Promise<unknown>;
      revoke(plugin: string, kind: string, pattern: string): Promise<unknown>;
    };
  };
}

declare global {
  interface Window { zilt: ZiltGlobal }
}

export type ZiltCommandErrors = {
  "add": never,
  "alertBox": string,
  "builtinEventHits": never,
  "checkUpdate": "OutOfMemory" | "SpawnFailed" | "UpdateNotConfigured",
  "clipboardMultiDemo": string,
  "clipboardReadDemo": "ClipboardNotAvailable",
  "clipboardRoundtrip": "ClipboardNotAvailable" | "ClipboardWriteFailed",
  "clipboardWriteDemo": "ClipboardNotAvailable" | "ClipboardWriteFailed",
  "dragStartDemo": string,
  "evalDemo": string,
  "exitApp": never,
  "failNow": "DemoFailure",
  "greet": "OutOfMemory",
  "installUpdate": "OutOfMemory" | "SpawnFailed" | "UpdateNotConfigured",
  "newWindowDemo": "OutOfMemory" | "WindowCreateFailed" | "WindowLimitReached",
  "notificationInteractiveDemo": string,
  "notificationStatusDemo": string,
  "notifyMe": never,
  "pickColorDemo": string,
  "pickFile": string,
  "pickFilesDemo": string,
  "pickFolderDemo": string,
  "pickFontDemo": string,
  "queryUser": never,
  "restartAfterUpdate": never,
  "saveFileDialog": string,
  "setMode": never,
  "startTicker": "LockedMemoryLimitExceeded" | "OutOfMemory" | "SystemResources" | "ThreadQuotaExceeded" | "Unexpected",
  "stopTicker": never,
  "streamDemo": "LockedMemoryLimitExceeded" | "OutOfMemory" | "SystemResources" | "ThreadQuotaExceeded" | "Unexpected",
  "webviewZoomDemo": string,
  "windowControlDemo": never,
  "windowTitleDemo": never,
};

export interface ZiltCommandMap {
  "add": { args: { a: number; b: number }; result: number; error: ZiltCommandErrors["add"] };
  "alertBox": { args: { text: string; title?: string; yes_no?: boolean }; result: { clicked: string }; error: ZiltCommandErrors["alertBox"] };
  "builtinEventHits": { args: { }; result: { hits: number }; error: ZiltCommandErrors["builtinEventHits"] };
  "checkUpdate": { args: { }; result: void; error: ZiltCommandErrors["checkUpdate"] };
  "clipboardMultiDemo": { args: { text?: string }; result: { ok: boolean; read_back?: string }; error: ZiltCommandErrors["clipboardMultiDemo"] };
  "clipboardReadDemo": { args: { }; result: { text?: string }; error: ZiltCommandErrors["clipboardReadDemo"] };
  "clipboardRoundtrip": { args: { text: string }; result: { ok: boolean; text?: string }; error: ZiltCommandErrors["clipboardRoundtrip"] };
  "clipboardWriteDemo": { args: { text: string }; result: { ok: boolean }; error: ZiltCommandErrors["clipboardWriteDemo"] };
  "dragStartDemo": { args: { file: string }; result: void; error: ZiltCommandErrors["dragStartDemo"] };
  "evalDemo": { args: { script?: string }; result: { result: string }; error: ZiltCommandErrors["evalDemo"] };
  "exitApp": { args: { }; result: void; error: ZiltCommandErrors["exitApp"] };
  "failNow": { args: { }; result: void; error: ZiltCommandErrors["failNow"] };
  "greet": { args: { name: string }; result: { message: string; length: number }; error: ZiltCommandErrors["greet"] };
  "installUpdate": { args: { }; result: void; error: ZiltCommandErrors["installUpdate"] };
  "newWindowDemo": { args: { title?: string; width?: number; height?: number; path?: string; x?: number; y?: number; visible?: boolean; resizable?: boolean; decorations?: boolean; transparent?: boolean; always_on_top?: boolean; skip_taskbar?: boolean; min_width?: number; min_height?: number; max_width?: number; max_height?: number; background_color?: number; close_requested_event?: boolean; icon_path?: string }; result: { id: number }; error: ZiltCommandErrors["newWindowDemo"] };
  "notificationInteractiveDemo": { args: { title?: string; body?: string }; result: void; error: ZiltCommandErrors["notificationInteractiveDemo"] };
  "notificationStatusDemo": { args: { }; result: { status: string }; error: ZiltCommandErrors["notificationStatusDemo"] };
  "notifyMe": { args: { title: string; body: string }; result: void; error: ZiltCommandErrors["notifyMe"] };
  "pickColorDemo": { args: { }; result: { rgb?: number }; error: ZiltCommandErrors["pickColorDemo"] };
  "pickFile": { args: { }; result: { path?: string }; error: ZiltCommandErrors["pickFile"] };
  "pickFilesDemo": { args: { }; result: { paths?: string[]; count: number }; error: ZiltCommandErrors["pickFilesDemo"] };
  "pickFolderDemo": { args: { }; result: { path?: string }; error: ZiltCommandErrors["pickFolderDemo"] };
  "pickFontDemo": { args: { }; result: { name?: string; size: number; bold: boolean }; error: ZiltCommandErrors["pickFontDemo"] };
  "queryUser": { args: { id: number }; result: { user?: { id: number; name: string } }; error: ZiltCommandErrors["queryUser"] };
  "restartAfterUpdate": { args: { }; result: void; error: ZiltCommandErrors["restartAfterUpdate"] };
  "saveFileDialog": { args: { default?: string }; result: { path?: string }; error: ZiltCommandErrors["saveFileDialog"] };
  "setMode": { args: { mode: "fast" | "slow" }; result: { applied: string }; error: ZiltCommandErrors["setMode"] };
  "startTicker": { args: { count: number; interval_ms: number }; result: void; error: ZiltCommandErrors["startTicker"] };
  "stopTicker": { args: { }; result: void; error: ZiltCommandErrors["stopTicker"] };
  "streamDemo": { args: { id: number; count?: number }; result: { ok: boolean }; error: ZiltCommandErrors["streamDemo"] };
  "webviewZoomDemo": { args: { factor?: number }; result: { ok: boolean; zoom: string }; error: ZiltCommandErrors["webviewZoomDemo"] };
  "windowControlDemo": { args: { action: "minimize" | "maximize" | "restore" | "fullscreen_on" | "fullscreen_off" | "show" | "hide" | "focus" | "close" | "set_title" | "set_size" | "set_position" | "always_on_top" | "not_always_on_top" | "skip_taskbar" | "show_taskbar"; title?: string; width?: number; height?: number; x?: number; y?: number }; result: { ok: boolean }; error: ZiltCommandErrors["windowControlDemo"] };
  "windowTitleDemo": { args: { title: string }; result: { ok: boolean }; error: ZiltCommandErrors["windowTitleDemo"] };
}

export type ZiltCommandName =
  | "add"
  | "alertBox"
  | "builtinEventHits"
  | "checkUpdate"
  | "clipboardMultiDemo"
  | "clipboardReadDemo"
  | "clipboardRoundtrip"
  | "clipboardWriteDemo"
  | "dragStartDemo"
  | "evalDemo"
  | "exitApp"
  | "failNow"
  | "greet"
  | "installUpdate"
  | "newWindowDemo"
  | "notificationInteractiveDemo"
  | "notificationStatusDemo"
  | "notifyMe"
  | "pickColorDemo"
  | "pickFile"
  | "pickFilesDemo"
  | "pickFolderDemo"
  | "pickFontDemo"
  | "queryUser"
  | "restartAfterUpdate"
  | "saveFileDialog"
  | "setMode"
  | "startTicker"
  | "stopTicker"
  | "streamDemo"
  | "webviewZoomDemo"
  | "windowControlDemo"
  | "windowTitleDemo"
;

export async function add(a: number, b: number): Promise<number> {
  try {
    return await window.zilt.invoke("add", { a, b }) as number;
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["add"]>("add", __ziltErrorCode(e) as ZiltCommandErrors["add"]);
  }
}

export async function alertBox(text: string, title?: string, yes_no?: boolean): Promise<{ clicked: string }> {
  try {
    return await window.zilt.invoke("alertBox", { text, title, yes_no }) as { clicked: string };
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["alertBox"]>("alertBox", __ziltErrorCode(e) as ZiltCommandErrors["alertBox"]);
  }
}

export async function builtinEventHits(): Promise<{ hits: number }> {
  try {
    return await window.zilt.invoke("builtinEventHits", {}) as { hits: number };
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["builtinEventHits"]>("builtinEventHits", __ziltErrorCode(e) as ZiltCommandErrors["builtinEventHits"]);
  }
}

export async function checkUpdate(): Promise<void> {
  try {
    await window.zilt.invoke("checkUpdate", {});
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["checkUpdate"]>("checkUpdate", __ziltErrorCode(e) as ZiltCommandErrors["checkUpdate"]);
  }
}

export async function clipboardMultiDemo(text?: string): Promise<{ ok: boolean; read_back?: string }> {
  try {
    return await window.zilt.invoke("clipboardMultiDemo", { text }) as { ok: boolean; read_back?: string };
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["clipboardMultiDemo"]>("clipboardMultiDemo", __ziltErrorCode(e) as ZiltCommandErrors["clipboardMultiDemo"]);
  }
}

export async function clipboardReadDemo(): Promise<{ text?: string }> {
  try {
    return await window.zilt.invoke("clipboardReadDemo", {}) as { text?: string };
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["clipboardReadDemo"]>("clipboardReadDemo", __ziltErrorCode(e) as ZiltCommandErrors["clipboardReadDemo"]);
  }
}

export async function clipboardRoundtrip(text: string): Promise<{ ok: boolean; text?: string }> {
  try {
    return await window.zilt.invoke("clipboardRoundtrip", { text }) as { ok: boolean; text?: string };
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["clipboardRoundtrip"]>("clipboardRoundtrip", __ziltErrorCode(e) as ZiltCommandErrors["clipboardRoundtrip"]);
  }
}

export async function clipboardWriteDemo(text: string): Promise<{ ok: boolean }> {
  try {
    return await window.zilt.invoke("clipboardWriteDemo", { text }) as { ok: boolean };
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["clipboardWriteDemo"]>("clipboardWriteDemo", __ziltErrorCode(e) as ZiltCommandErrors["clipboardWriteDemo"]);
  }
}

export async function dragStartDemo(file: string): Promise<void> {
  try {
    await window.zilt.invoke("dragStartDemo", { file });
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["dragStartDemo"]>("dragStartDemo", __ziltErrorCode(e) as ZiltCommandErrors["dragStartDemo"]);
  }
}

export async function evalDemo(script?: string): Promise<{ result: string }> {
  try {
    return await window.zilt.invoke("evalDemo", { script }) as { result: string };
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["evalDemo"]>("evalDemo", __ziltErrorCode(e) as ZiltCommandErrors["evalDemo"]);
  }
}

export async function exitApp(): Promise<void> {
  try {
    await window.zilt.invoke("exitApp", {});
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["exitApp"]>("exitApp", __ziltErrorCode(e) as ZiltCommandErrors["exitApp"]);
  }
}

export async function failNow(): Promise<void> {
  try {
    await window.zilt.invoke("failNow", {});
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["failNow"]>("failNow", __ziltErrorCode(e) as ZiltCommandErrors["failNow"]);
  }
}

export async function greet(name: string): Promise<{ message: string; length: number }> {
  try {
    return await window.zilt.invoke("greet", { name }) as { message: string; length: number };
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["greet"]>("greet", __ziltErrorCode(e) as ZiltCommandErrors["greet"]);
  }
}

export async function installUpdate(): Promise<void> {
  try {
    await window.zilt.invoke("installUpdate", {});
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["installUpdate"]>("installUpdate", __ziltErrorCode(e) as ZiltCommandErrors["installUpdate"]);
  }
}

export async function newWindowDemo(title?: string, width?: number, height?: number, path?: string, x?: number, y?: number, visible?: boolean, resizable?: boolean, decorations?: boolean, transparent?: boolean, always_on_top?: boolean, skip_taskbar?: boolean, min_width?: number, min_height?: number, max_width?: number, max_height?: number, background_color?: number, close_requested_event?: boolean, icon_path?: string): Promise<{ id: number }> {
  try {
    return await window.zilt.invoke("newWindowDemo", { title, width, height, path, x, y, visible, resizable, decorations, transparent, always_on_top, skip_taskbar, min_width, min_height, max_width, max_height, background_color, close_requested_event, icon_path }) as { id: number };
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["newWindowDemo"]>("newWindowDemo", __ziltErrorCode(e) as ZiltCommandErrors["newWindowDemo"]);
  }
}

export async function notificationInteractiveDemo(title?: string, body?: string): Promise<void> {
  try {
    await window.zilt.invoke("notificationInteractiveDemo", { title, body });
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["notificationInteractiveDemo"]>("notificationInteractiveDemo", __ziltErrorCode(e) as ZiltCommandErrors["notificationInteractiveDemo"]);
  }
}

export async function notificationStatusDemo(): Promise<{ status: string }> {
  try {
    return await window.zilt.invoke("notificationStatusDemo", {}) as { status: string };
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["notificationStatusDemo"]>("notificationStatusDemo", __ziltErrorCode(e) as ZiltCommandErrors["notificationStatusDemo"]);
  }
}

export async function notifyMe(title: string, body: string): Promise<void> {
  try {
    await window.zilt.invoke("notifyMe", { title, body });
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["notifyMe"]>("notifyMe", __ziltErrorCode(e) as ZiltCommandErrors["notifyMe"]);
  }
}

export async function pickColorDemo(): Promise<{ rgb?: number }> {
  try {
    return await window.zilt.invoke("pickColorDemo", {}) as { rgb?: number };
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["pickColorDemo"]>("pickColorDemo", __ziltErrorCode(e) as ZiltCommandErrors["pickColorDemo"]);
  }
}

export async function pickFile(): Promise<{ path?: string }> {
  try {
    return await window.zilt.invoke("pickFile", {}) as { path?: string };
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["pickFile"]>("pickFile", __ziltErrorCode(e) as ZiltCommandErrors["pickFile"]);
  }
}

export async function pickFilesDemo(): Promise<{ paths?: string[]; count: number }> {
  try {
    return await window.zilt.invoke("pickFilesDemo", {}) as { paths?: string[]; count: number };
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["pickFilesDemo"]>("pickFilesDemo", __ziltErrorCode(e) as ZiltCommandErrors["pickFilesDemo"]);
  }
}

export async function pickFolderDemo(): Promise<{ path?: string }> {
  try {
    return await window.zilt.invoke("pickFolderDemo", {}) as { path?: string };
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["pickFolderDemo"]>("pickFolderDemo", __ziltErrorCode(e) as ZiltCommandErrors["pickFolderDemo"]);
  }
}

export async function pickFontDemo(): Promise<{ name?: string; size: number; bold: boolean }> {
  try {
    return await window.zilt.invoke("pickFontDemo", {}) as { name?: string; size: number; bold: boolean };
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["pickFontDemo"]>("pickFontDemo", __ziltErrorCode(e) as ZiltCommandErrors["pickFontDemo"]);
  }
}

export async function queryUser(id: number): Promise<{ user?: { id: number; name: string } }> {
  try {
    return await window.zilt.invoke("queryUser", { id }) as { user?: { id: number; name: string } };
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["queryUser"]>("queryUser", __ziltErrorCode(e) as ZiltCommandErrors["queryUser"]);
  }
}

export async function restartAfterUpdate(): Promise<void> {
  try {
    await window.zilt.invoke("restartAfterUpdate", {});
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["restartAfterUpdate"]>("restartAfterUpdate", __ziltErrorCode(e) as ZiltCommandErrors["restartAfterUpdate"]);
  }
}

export async function saveFileDialog(args: { default?: string }): Promise<{ path?: string }> {
  try {
    return await window.zilt.invoke("saveFileDialog", args ?? {}) as { path?: string };
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["saveFileDialog"]>("saveFileDialog", __ziltErrorCode(e) as ZiltCommandErrors["saveFileDialog"]);
  }
}

export async function setMode(mode: "fast" | "slow"): Promise<{ applied: string }> {
  try {
    return await window.zilt.invoke("setMode", { mode }) as { applied: string };
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["setMode"]>("setMode", __ziltErrorCode(e) as ZiltCommandErrors["setMode"]);
  }
}

export async function startTicker(count: number, interval_ms: number): Promise<void> {
  try {
    await window.zilt.invoke("startTicker", { count, interval_ms });
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["startTicker"]>("startTicker", __ziltErrorCode(e) as ZiltCommandErrors["startTicker"]);
  }
}

export async function stopTicker(): Promise<void> {
  try {
    await window.zilt.invoke("stopTicker", {});
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["stopTicker"]>("stopTicker", __ziltErrorCode(e) as ZiltCommandErrors["stopTicker"]);
  }
}

export async function streamDemo(id: number, count?: number): Promise<{ ok: boolean }> {
  try {
    return await window.zilt.invoke("streamDemo", { id, count }) as { ok: boolean };
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["streamDemo"]>("streamDemo", __ziltErrorCode(e) as ZiltCommandErrors["streamDemo"]);
  }
}

export async function webviewZoomDemo(factor?: number): Promise<{ ok: boolean; zoom: string }> {
  try {
    return await window.zilt.invoke("webviewZoomDemo", { factor }) as { ok: boolean; zoom: string };
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["webviewZoomDemo"]>("webviewZoomDemo", __ziltErrorCode(e) as ZiltCommandErrors["webviewZoomDemo"]);
  }
}

export async function windowControlDemo(action: "minimize" | "maximize" | "restore" | "fullscreen_on" | "fullscreen_off" | "show" | "hide" | "focus" | "close" | "set_title" | "set_size" | "set_position" | "always_on_top" | "not_always_on_top" | "skip_taskbar" | "show_taskbar", title?: string, width?: number, height?: number, x?: number, y?: number): Promise<{ ok: boolean }> {
  try {
    return await window.zilt.invoke("windowControlDemo", { action, title, width, height, x, y }) as { ok: boolean };
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["windowControlDemo"]>("windowControlDemo", __ziltErrorCode(e) as ZiltCommandErrors["windowControlDemo"]);
  }
}

export async function windowTitleDemo(title: string): Promise<{ ok: boolean }> {
  try {
    return await window.zilt.invoke("windowTitleDemo", { title }) as { ok: boolean };
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["windowTitleDemo"]>("windowTitleDemo", __ziltErrorCode(e) as ZiltCommandErrors["windowTitleDemo"]);
  }
}

export interface ZiltEventMap {
  "channelUp": { id: number; seq?: number; data_b64: string; sum?: number },
  "dragStartUp": { files: string[] },
  "frontendLog": { msg: string },
  "hotkey": { id: string },
  "menu": { id: string },
  "secondWindowProbe": { ok?: boolean; win_id?: number; err?: string },
  "smokeResult": { greet?: boolean; add?: boolean; fail?: boolean; user?: boolean; event?: boolean; mode?: boolean; clip?: boolean; win?: boolean; range?: boolean; winevent?: boolean; windowapi?: boolean; eval?: boolean; webview?: boolean; capability?: boolean; clipmulti?: boolean; notification?: boolean; acl?: boolean; spa?: boolean; traycheck?: boolean; taskbar?: boolean; hotkey?: boolean; sysinfo?: boolean; appearance?: boolean; autostart?: boolean; storage?: boolean; peripheral?: boolean; services?: boolean; http?: boolean; ws?: boolean; webviews?: boolean; proc?: boolean; partition?: boolean; wincontrol?: boolean; fsops?: boolean; channel?: boolean; initupd?: boolean; http2?: boolean; wss?: boolean; zigev?: boolean; acl2?: boolean; fs2?: boolean; cdp?: boolean; shot?: boolean; hdrs?: boolean; find?: boolean; proxy?: boolean; overlay?: boolean; proto?: boolean; ua?: boolean; scheme?: boolean; privacy?: boolean; monitor?: boolean; exp2?: boolean; res?: boolean; dpapi?: boolean; binipc?: boolean; postbody?: boolean; upload?: boolean; iso?: boolean; sidecar?: boolean; comp?: boolean; win3?: boolean; pdf?: boolean; acc?: boolean; sys2?: boolean; bchan?: boolean; v04?: boolean; gpu?: boolean; bcount?: boolean; bp?: boolean; tus?: boolean; v042?: boolean; sched?: boolean; secret?: boolean; bench?: boolean; plugin?: boolean; wnhook?: boolean; wvua?: boolean; wvreparent?: boolean; wvcdp?: boolean; inspect?: boolean; appquit?: boolean; fatal?: string },
  "updateInfo": { version: string; notes?: string },
  "updateStaged": { version: string },
  "updaterFailed": { stage: string; err: string },
  "windowMoved": { id: number; x: number; y: number },
  "wmlProbe": { id?: string; value?: string; checked?: boolean },
}

export interface ZiltBuiltinEventMap {
  "trayMenu": { id: string },
  "dropFiles": { files: string[] },
  "deepLink": { url?: string; files: string[]; parsed?: { positional: string[]; flags: { key: string; value: string | null }[]; subcommand: string | null } },
  "windowResized": { id: number; width: number; height: number },
  "windowFocus": { id: number },
  "windowBlur": { id: number },
  "windowThemeChanged": { id: number; theme: string },
  "windowScaleFactorChanged": { id: number; scale_factor: number; dpi: number },
  "windowCloseRequested": { id: number },
  "windowDestroyed": { id: number },
  "__reload": null,
}

export type ZiltEventPayloads = ZiltEventMap & Omit<ZiltBuiltinEventMap, keyof ZiltEventMap>;

export type ZiltEventName = keyof ZiltEventPayloads;

export function onEvent<K extends keyof ZiltEventPayloads>(
  name: K,
  cb: (payload: ZiltEventPayloads[K]) => void,
): void {
  window.zilt.on(name, cb as (payload: any) => void);
}
