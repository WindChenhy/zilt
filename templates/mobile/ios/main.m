// 极薄 iOS launcher（v0.9.0）。
//
// 应用逻辑（UIApplicationMain / 窗口 / WKWebView / IPC）全在 libzilt.a 里，
// 这里只负责把控制权交给它——与 DESIGN_v0.9-v0.10_mobile.md §6.4 的约定一致。
// 等价 Swift 写法：
//     zilt_ios_start()
//     while true { RunLoop.main.run() }   // 实际不需要：UIApplicationMain 自己跑 runloop
// 用 ObjC 是为了少一层 Swift 运行时链接（CI 上更少活动件）。
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#include <string.h>

// libzilt.a 导出（Zig: src/mobile_ios_main.zig → pub export fn zilt_ios_start）
void zilt_ios_start(void);

// v0.10.7：原生插件旧 C ABI（兼容保留；旧插件无需改动）
typedef void (*zilt_native_invoke_fn)(void *ctx, const char *command, const char *args_json, const char *request_id);
void zilt_native_plugin_register(const char *name, const char *commands_json, zilt_native_invoke_fn invoke, void *ctx);

// v0.12.3：新 C ABI——回调携带调用方窗口上下文（window_id / 主线程标记 / UIViewController*）
typedef struct {
    unsigned int window_id;
    int is_main_thread;
    void *view_controller;
} zilt_native_invoke_ctx;
typedef void (*zilt_native_invoke_ex_fn)(void *ctx, const zilt_native_invoke_ctx *window, const char *command, const char *args_json, const char *request_id);
void zilt_native_plugin_register_ex(const char *name, const char *commands_json, zilt_native_invoke_ex_fn invoke, void *ctx);
void zilt_native_plugin_resolve(const char *request_id, int ok, const char *result_json);

// demoNative（新 ABI）：回显 args 并附带窗口上下文（CI 断言 windowId / hasViewController / mainThread）
static void demo_native_invoke_ex(void *ctx, const zilt_native_invoke_ctx *window, const char *command, const char *args_json, const char *request_id) {
    (void)ctx;
    (void)command;
    NSData *in_data = [NSData dataWithBytes:args_json length:strlen(args_json)];
    id parsed = [NSJSONSerialization JSONObjectWithData:in_data options:0 error:nil];
    NSMutableDictionary *obj = [NSMutableDictionary dictionary];
    if ([parsed isKindOfClass:[NSDictionary class]]) {
        [obj addEntriesFromDictionary:(NSDictionary *)parsed];
    }
    obj[@"ctx"] = @{
        @"windowId": @(window->window_id),
        @"mainThread": (window->is_main_thread != 0) ? @YES : @NO,
        @"hasViewController": (window->view_controller != NULL) ? @YES : @NO,
        @"platform": @"ios",
    };
    NSData *out_data = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
    if (out_data == nil) {
        zilt_native_plugin_resolve(request_id, 0, "InvalidArgs");
        return;
    }
    NSString *out = [[NSString alloc] initWithData:out_data encoding:NSUTF8StringEncoding];
    zilt_native_plugin_resolve(request_id, 1, out.UTF8String);
}

// legacyNative（旧 ABI）：原样回显 args，验证兼容 shim 不破坏旧插件
static void legacy_native_invoke(void *ctx, const char *command, const char *args_json, const char *request_id) {
    (void)ctx;
    (void)command;
    zilt_native_plugin_resolve(request_id, 1, args_json);
}

int main(int argc, char *argv[]) {
    (void)argc;
    (void)argv;
    zilt_native_plugin_register_ex("demoNative", "[\"echo\"]", demo_native_invoke_ex, NULL);
    zilt_native_plugin_register("legacyNative", "[\"echo\"]", legacy_native_invoke, NULL);
    zilt_ios_start();
    return 0;
}
