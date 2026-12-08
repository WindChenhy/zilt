// 极薄 iOS launcher（v0.9.0）。
//
// 应用逻辑（UIApplicationMain / 窗口 / WKWebView / IPC）全在 libzilt.a 里，
// 这里只负责把控制权交给它——与 DESIGN_v0.9-v0.10_mobile.md §6.4 的约定一致。
// 等价 Swift 写法：
//     zilt_ios_start()
//     while true { RunLoop.main.run() }   // 实际不需要：UIApplicationMain 自己跑 runloop
// 用 ObjC 是为了少一层 Swift 运行时链接（CI 上更少活动件）。
#import <UIKit/UIKit.h>

// libzilt.a 导出（Zig: src/mobile_ios_main.zig → pub export fn zilt_ios_start）
void zilt_ios_start(void);

// v0.10.7：原生插件 C ABI（示例插件 demoNative.echo 原样回显 args）
typedef void (*zilt_native_invoke_fn)(void *ctx, const char *command, const char *args_json, const char *request_id);
void zilt_native_plugin_register(const char *name, const char *commands_json, zilt_native_invoke_fn invoke, void *ctx);
void zilt_native_plugin_resolve(const char *request_id, int ok, const char *result_json);

static void demo_native_invoke(void *ctx, const char *command, const char *args_json, const char *request_id) {
    (void)ctx;
    (void)command;
    zilt_native_plugin_resolve(request_id, 1, args_json);
}

int main(int argc, char *argv[]) {
    (void)argc;
    (void)argv;
    zilt_native_plugin_register("demoNative", "[\"echo\"]", demo_native_invoke, NULL);
    zilt_ios_start();
    return 0;
}
