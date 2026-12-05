//! v0.10.0：JNI 最小绑定（Android NDK）。
//!
//! 只声明实际用到的函数槽位；`JNINativeInterface` 的布局按 JNI 规范逐一保留
//! （未用槽位用 `?*const anyopaque` 数组占位，保持指针宽度）。函数表来自
//! NDK `jni.h` 的 translate-c 结果，槽位顺序与 ABI 一致。
//!
//! 线程模型：JNI_OnLoad 缓存 JavaVM；Java 回调直接带 env，Zig 主动回调
//! Kotlin 时用 `Guard.acquire()`（已附加则复用，未附加则 attach + detach）。
//! `g_bridge_class` 在 UI 线程的 nativeStart 里建全局引用——native 线程
//! FindClass 会走 bootstrap classloader，找不到应用类。

const std = @import("std");

pub const jint = i32;
pub const jlong = i64;
pub const jsize = jint;
pub const jboolean = u8;
pub const jbyte = i8;
pub const jchar = u16;
pub const jshort = i16;
pub const jfloat = f32;
pub const jdouble = f64;
pub const jobject = *anyopaque;
pub const jclass = jobject;
pub const jstring = jobject;
pub const jthrowable = jobject;
pub const jmethodID = *anyopaque;
pub const jfieldID = *anyopaque;
pub const jarray = jobject;
pub const jvalue = extern union {
    z: jboolean,
    b: jbyte,
    c: jchar,
    s: jshort,
    i: jint,
    j: jlong,
    f: jfloat,
    d: jdouble,
    l: ?jobject,
};

pub const Env = *const JNINativeInterface;
pub const VM = *const JNIInvokeInterface;

pub const JNI_VERSION_1_6: jint = 0x0001_0006;
pub const JNI_OK: jint = 0;

pub const JNINativeInterface = extern struct {
    reserved: [4]?*anyopaque,
    GetVersion: ?*const fn (?*Env) callconv(.c) jint,
    // DefineClass
    _5: [1]?*const anyopaque,
    FindClass: ?*const fn (?*Env, [*:0]const u8) callconv(.c) ?jclass,
    // FromReflectedMethod .. ToReflectedField
    _7_12: [6]?*const anyopaque,
    // Throw, ThrowNew
    _13_14: [2]?*const anyopaque,
    ExceptionOccurred: ?*const fn (?*Env) callconv(.c) ?jthrowable,
    ExceptionDescribe: ?*const fn (?*Env) callconv(.c) void,
    ExceptionClear: ?*const fn (?*Env) callconv(.c) void,
    // FatalError, PushLocalFrame, PopLocalFrame
    _18_20: [3]?*const anyopaque,
    NewGlobalRef: ?*const fn (?*Env, jobject) callconv(.c) ?jobject,
    DeleteGlobalRef: ?*const fn (?*Env, jobject) callconv(.c) void,
    DeleteLocalRef: ?*const fn (?*Env, jobject) callconv(.c) void,
    // IsSameObject .. IsInstanceOf（24..32）
    _24_32: [9]?*const anyopaque,
    GetMethodID: ?*const fn (?*Env, jclass, [*:0]const u8, [*:0]const u8) callconv(.c) ?jmethodID,
    // CallObjectMethod, CallObjectMethodV
    _34_35: [2]?*const anyopaque,
    CallObjectMethodA: ?*const fn (?*Env, jobject, jmethodID, ?[*]const jvalue) callconv(.c) ?jobject,
    // CallBoolean..CallVoid（37..63）
    _37_63: [27]?*const anyopaque,
    // CallNonvirtualObject..CallNonvirtualVoid（64..93）
    _64_93: [30]?*const anyopaque,
    // GetFieldID + 9 getters + 9 setters（94..112）
    _94_112: [19]?*const anyopaque,
    GetStaticMethodID: ?*const fn (?*Env, jclass, [*:0]const u8, [*:0]const u8) callconv(.c) ?jmethodID,
    // CallStaticObjectMethod, V
    _114_115: [2]?*const anyopaque,
    CallStaticObjectMethodA: ?*const fn (?*Env, jclass, jmethodID, ?[*]const jvalue) callconv(.c) ?jobject,
    // CallStaticBoolean..CallStaticDouble（117..140）
    _117_140: [24]?*const anyopaque,
    // CallStaticVoidMethod, V
    _141_142: [2]?*const anyopaque,
    CallStaticVoidMethodA: ?*const fn (?*Env, jclass, jmethodID, ?[*]const jvalue) callconv(.c) void,
    // GetStaticFieldID + getters + setters（144..162）
    _144_162: [19]?*const anyopaque,
    // NewString, GetStringLength, GetStringChars, ReleaseStringChars
    _163_166: [4]?*const anyopaque,
    NewStringUTF: ?*const fn (?*Env, [*:0]const u8) callconv(.c) ?jstring,
    GetStringUTFLength: ?*const fn (?*Env, jstring) callconv(.c) jsize,
    GetStringUTFChars: ?*const fn (?*Env, jstring, ?*jboolean) callconv(.c) ?[*:0]const u8,
    ReleaseStringUTFChars: ?*const fn (?*Env, jstring, [*:0]const u8) callconv(.c) void,
    // GetArrayLength .. GetObjectRefType（171..227）
    _171_227: [57]?*const anyopaque,
    ExceptionCheck: ?*const fn (?*Env) callconv(.c) jboolean,
};

pub const JNIInvokeInterface = extern struct {
    reserved: [3]?*anyopaque,
    DestroyJavaVM: ?*const fn (?*VM) callconv(.c) jint,
    AttachCurrentThread: ?*const fn (?*VM, ?*?*Env, ?*anyopaque) callconv(.c) jint,
    DetachCurrentThread: ?*const fn (?*VM) callconv(.c) jint,
    GetEnv: ?*const fn (?*VM, ?*?*Env, jint) callconv(.c) jint,
    AttachCurrentThreadAsDaemon: ?*const fn (?*VM, ?*?*Env, ?*anyopaque) callconv(.c) jint,
};

var g_vm: ?*VM = null;
var g_bridge_class: ?jclass = null;

pub fn setVm(vm: ?*VM) void {
    g_vm = vm;
}

pub fn setBridgeClass(env: ?*Env, class: jclass) void {
    if (g_bridge_class) |old| {
        if (env) |e| {
            if (e.*.DeleteGlobalRef) |del| del(env, old);
        }
        g_bridge_class = null;
    }
    const e = env orelse return;
    if (e.*.NewGlobalRef) |global| g_bridge_class = global(env, class);
}

/// 取当前线程的 env；必要时 attach（deinit 时 detach）。
pub const Guard = struct {
    env: *Env,
    attached: bool,

    pub fn deinit(self: *const Guard) void {
        if (!self.attached) return;
        const vm = g_vm orelse return;
        if (vm.*.DetachCurrentThread) |detach| _ = detach(vm);
    }
};

pub fn acquire() ?Guard {
    const vm = g_vm orelse return null;
    var env: ?*Env = null;
    if (vm.*.GetEnv) |get| {
        if (get(vm, &env, JNI_VERSION_1_6) == JNI_OK) {
            if (env) |e| return .{ .env = e, .attached = false };
        }
    }
    if (vm.*.AttachCurrentThread) |attach| {
        if (attach(vm, &env, null) == JNI_OK) {
            if (env) |e| return .{ .env = e, .attached = true };
        }
    }
    return null;
}

pub fn bridgeClass() ?jclass {
    return g_bridge_class;
}

pub fn clearException(env: ?*Env) void {
    const e = env orelse return;
    if (e.*.ExceptionCheck) |check| {
        if (check(env) != 0) {
            if (e.*.ExceptionDescribe) |describe| describe(env);
            if (e.*.ExceptionClear) |clear| clear(env);
        }
    }
}

pub fn newString(env: ?*Env, bytes: []const u8) ?jstring {
    const e = env orelse return null;
    const mem = std.heap.page_allocator.alloc(u8, bytes.len + 1) catch return null;
    defer std.heap.page_allocator.free(mem);
    @memcpy(mem[0..bytes.len], bytes);
    mem[bytes.len] = 0;
    return (e.*.NewStringUTF orelse return null)(env, @ptrCast(mem.ptr));
}

pub fn stringToUtf8(env: ?*Env, alloc: std.mem.Allocator, str: ?jstring) ?[]u8 {
    const e = env orelse return null;
    const s = str orelse return null;
    const get = e.*.GetStringUTFChars orelse return null;
    const chars = get(env, s, null) orelse return null;
    defer if (e.*.ReleaseStringUTFChars) |release| release(env, s, chars);
    return alloc.dupe(u8, std.mem.span(chars)) catch null;
}

pub fn staticMethod(env: ?*Env, name: [*:0]const u8, sig: [*:0]const u8) ?jmethodID {
    const e = env orelse return null;
    const class = g_bridge_class orelse return null;
    const get = e.*.GetStaticMethodID orelse return null;
    const id = get(env, class, name, sig);
    clearException(env);
    return id;
}

pub fn callStaticVoid(env: ?*Env, name: [*:0]const u8, sig: [*:0]const u8, args: ?[*]const jvalue) bool {
    const e = env orelse return false;
    const class = g_bridge_class orelse return false;
    const id = staticMethod(env, name, sig) orelse return false;
    const call = e.*.CallStaticVoidMethodA orelse return false;
    call(env, class, id, args);
    clearException(env);
    return true;
}

pub fn callStaticObject(env: ?*Env, name: [*:0]const u8, sig: [*:0]const u8, args: ?[*]const jvalue) ?jobject {
    const e = env orelse return null;
    const class = g_bridge_class orelse return null;
    const id = staticMethod(env, name, sig) orelse return null;
    const call = e.*.CallStaticObjectMethodA orelse return null;
    const out = call(env, class, id, args);
    clearException(env);
    return out;
}

/// 单字符串参数调用（`(Ljava/lang/String;)V` / `(...)Ljava/lang/String;` 等）。
pub fn callWithString(
    env: ?*Env,
    name: [*:0]const u8,
    sig: [*:0]const u8,
    text: []const u8,
    comptime returns_object: bool,
) if (returns_object) ?jstring else bool {
    const s = newString(env, text) orelse return if (returns_object) null else false;
    defer if (env) |e| if (e.*.DeleteLocalRef) |del| del(env, s);
    var args = [_]jvalue{.{ .l = s }};
    if (returns_object) return callStaticObject(env, name, sig, &args);
    return callStaticVoid(env, name, sig, &args);
}

// ---------------------------------------------------------------------------
// 纯逻辑测试（宿主可跑；不触碰 JNI）
// ---------------------------------------------------------------------------
const testing = std.testing;

test "v0.10.0: JNI 函数表槽位与 ABI 序号一致" {
    // NDK jni.h 的 JNINativeInterface 到 GetObjectRefType 为止共 229 槽；
    // 抽查关键槽位的字节偏移（64 位指针 = 8 字节）。
    try testing.expectEqual(@as(usize, 6 * 8), @offsetOf(JNINativeInterface, "FindClass"));
    try testing.expectEqual(@as(usize, 33 * 8), @offsetOf(JNINativeInterface, "GetMethodID"));
    try testing.expectEqual(@as(usize, 113 * 8), @offsetOf(JNINativeInterface, "GetStaticMethodID"));
    try testing.expectEqual(@as(usize, 116 * 8), @offsetOf(JNINativeInterface, "CallStaticObjectMethodA"));
    try testing.expectEqual(@as(usize, 167 * 8), @offsetOf(JNINativeInterface, "NewStringUTF"));
    try testing.expectEqual(@as(usize, 169 * 8), @offsetOf(JNINativeInterface, "GetStringUTFChars"));
    try testing.expectEqual(@as(usize, 228 * 8), @offsetOf(JNINativeInterface, "ExceptionCheck"));
    try testing.expectEqual(@as(usize, 229 * 8), @sizeOf(JNINativeInterface));
}

test "v0.10.0: jvalue 长度为 8 字节" {
    try testing.expectEqual(@as(usize, 8), @sizeOf(jvalue));
}
