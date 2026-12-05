//! v0.10.3：iOS Keychain（Security.framework 链接期绑定）。
//!
//! 与 macOS 的 `macos/keychain.zig` 语义一致（kSecClassGenericPassword，
//! kSecAttrService=app_id，kSecAttrAccount=key，store.json 落 `secret:` 标记），
//! 但 iOS 不能依赖 dlopen 系统框架路径：Security/CoreFoundation 由 Xcode
//! 直接链接，这里用 `extern "c"` 符号。
//!
//! 组合成 Android Keystore 的对等实现，前端 store 语义完全一致：
//! get 透明解密、all 返回明文、remove 同时清密钥材料。

const std = @import("std");

pub const marker = "secret:";

pub const errSecSuccess: i32 = 0;
pub const errSecItemNotFound: i32 = -25300;

/// 最近一次 SecItemAdd 的 OSStatus（失败诊断用；-34018 = 缺 entitlement）。
pub var last_status: i32 = errSecSuccess;

const CFRef = *const anyopaque;
const CFStringEncodingUTF8: u32 = 0x0800_0100;

const CFStringCreateWithBytesFn = *const fn (?*anyopaque, ?[*]const u8, c_long, u32, u8) callconv(.c) ?CFRef;
const CFDataCreateFn = *const fn (?*anyopaque, ?[*]const u8, c_long) callconv(.c) ?CFRef;
const CFDataGetBytePtrFn = *const fn (?CFRef) callconv(.c) ?[*]const u8;
const CFDataGetLengthFn = *const fn (?CFRef) callconv(.c) c_long;
const CFDictionaryCreateFn = *const fn (?*anyopaque, [*]const ?CFRef, [*]const ?CFRef, c_long, ?*const anyopaque, ?*const anyopaque) callconv(.c) ?CFRef;
const CFReleaseFn = *const fn (?CFRef) callconv(.c) void;

extern "c" fn CFStringCreateWithBytes(alloc: ?*anyopaque, bytes: ?[*]const u8, num_bytes: c_long, encoding: u32, external: u8) ?CFRef;
extern "c" fn CFDataCreate(alloc: ?*anyopaque, bytes: ?[*]const u8, length: c_long) ?CFRef;
extern "c" fn CFDataGetBytePtr(data: ?CFRef) ?[*]const u8;
extern "c" fn CFDataGetLength(data: ?CFRef) c_long;
extern "c" fn CFDictionaryCreate(alloc: ?*anyopaque, keys: [*]const ?CFRef, values: [*]const ?CFRef, num_values: c_long, key_cb: ?*const anyopaque, value_cb: ?*const anyopaque) ?CFRef;
extern "c" fn CFRelease(cf: ?CFRef) void;
extern "c" fn SecItemAdd(attributes: ?CFRef, result: ?*?CFRef) i32;
extern "c" fn SecItemCopyMatching(query: ?CFRef, result: ?*?CFRef) i32;
extern "c" fn SecItemDelete(query: ?CFRef) i32;

extern "c" var kSecClass: CFRef;
extern "c" var kSecClassGenericPassword: CFRef;
extern "c" var kSecAttrService: CFRef;
extern "c" var kSecAttrAccount: CFRef;
extern "c" var kSecValueData: CFRef;
extern "c" var kSecReturnData: CFRef;
extern "c" var kSecMatchLimit: CFRef;
extern "c" var kSecMatchLimitOne: CFRef;
extern "c" var kCFBooleanTrue: CFRef;

const DictCallbacks = extern struct {
    version: c_long,
    retain: ?*const anyopaque,
    release: ?*const anyopaque,
    copy_description: ?*const anyopaque,
    equal: ?*const anyopaque,
    hash: ?*const anyopaque,
};
extern "c" var kCFTypeDictionaryKeyCallBacks: DictCallbacks;
extern "c" var kCFTypeDictionaryValueCallBacks: DictCallbacks;

fn cfString(bytes: []const u8) ?CFRef {
    return CFStringCreateWithBytes(null, bytes.ptr, @intCast(bytes.len), CFStringEncodingUTF8, 0);
}

fn dictionary(keys: []const ?CFRef, values: []const ?CFRef) ?CFRef {
    return CFDictionaryCreate(
        null,
        keys.ptr,
        values.ptr,
        @intCast(keys.len),
        @ptrCast(&kCFTypeDictionaryKeyCallBacks),
        @ptrCast(&kCFTypeDictionaryValueCallBacks),
    );
}

pub fn storeValue(app_id: []const u8, key: []const u8, secret: []const u8) !void {
    const service = cfString(app_id) orelse return error.KeychainStringFailed;
    defer CFRelease(service);
    const account = cfString(key) orelse return error.KeychainStringFailed;
    defer CFRelease(account);
    const data = CFDataCreate(null, secret.ptr, @intCast(secret.len)) orelse return error.KeychainDataFailed;
    defer CFRelease(data);

    const del_keys = [_]?CFRef{ kSecClass, kSecAttrService, kSecAttrAccount };
    const del_vals = [_]?CFRef{ kSecClassGenericPassword, service, account };
    const del_query = dictionary(&del_keys, &del_vals) orelse return error.KeychainDictFailed;
    defer CFRelease(del_query);
    _ = SecItemDelete(del_query);

    const add_keys = [_]?CFRef{ kSecClass, kSecAttrService, kSecAttrAccount, kSecValueData };
    const add_vals = [_]?CFRef{ kSecClassGenericPassword, service, account, data };
    const attrs = dictionary(&add_keys, &add_vals) orelse return error.KeychainDictFailed;
    defer CFRelease(attrs);
    last_status = SecItemAdd(attrs, null);
    if (last_status != errSecSuccess) return error.KeychainStoreFailed;
}

pub fn lookupValue(alloc: std.mem.Allocator, app_id: []const u8, key: []const u8) ?[]u8 {
    const service = cfString(app_id) orelse return null;
    defer CFRelease(service);
    const account = cfString(key) orelse return null;
    defer CFRelease(account);

    const keys = [_]?CFRef{ kSecClass, kSecAttrService, kSecAttrAccount, kSecReturnData, kSecMatchLimit };
    const vals = [_]?CFRef{ kSecClassGenericPassword, service, account, kCFBooleanTrue, kSecMatchLimitOne };
    const query = dictionary(&keys, &vals) orelse return null;
    defer CFRelease(query);

    var result: ?CFRef = null;
    if (SecItemCopyMatching(query, &result) != errSecSuccess) return null;
    const data = result orelse return null;
    defer CFRelease(data);
    const ptr = CFDataGetBytePtr(data) orelse return null;
    const len = CFDataGetLength(data);
    if (len < 0) return null;
    return alloc.dupe(u8, ptr[0..@intCast(len)]) catch null;
}

pub fn deleteValue(app_id: []const u8, key: []const u8) bool {
    const service = cfString(app_id) orelse return false;
    defer CFRelease(service);
    const account = cfString(key) orelse return false;
    defer CFRelease(account);
    const keys = [_]?CFRef{ kSecClass, kSecAttrService, kSecAttrAccount };
    const vals = [_]?CFRef{ kSecClassGenericPassword, service, account };
    const query = dictionary(&keys, &vals) orelse return false;
    defer CFRelease(query);
    return SecItemDelete(query) == errSecSuccess;
}

const testing = std.testing;

test "v0.10.3: iOS Keychain 常量与 macOS 同形态" {
    try testing.expectEqualStrings("secret:", marker);
    try testing.expectEqual(@as(i32, 0), errSecSuccess);
    try testing.expectEqual(@as(i32, -25300), errSecItemNotFound);
}
