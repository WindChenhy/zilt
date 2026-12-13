// iOS 场景激活的 Swift 薄封装（v0.10.11）。
//
// 为什么需要它：`UISceneSessionActivationRequest` 是 Swift struct，在 ObjC 侧只暴露
// Apple 自己的桥接初始化器 `_initWithSession:role:`（私有 API）。直接用它在功能上可行，
// 但上架审核有风险。这里用 10 行 Swift 调公开 API，Zig 侧只经 ObjC 运行时转发。
//
// 编译：`ios/build.sh` 用 `xcrun --sdk <sdk> swiftc` 把它编成 .o，再与 main.o / libzilt.a 链接。
// 系统版本：最低 iOS 15，`UISceneSessionActivationRequest` 需 iOS 17+，以下用 available 判定；
// 15/16 返回 false，由 Zig 侧回落到 `requestSceneSessionActivation:userActivity:options:error:`。

import UIKit

@objc(ZiltSceneOpener)
public final class ZiltSceneOpener: NSObject {
    /// 请求系统激活一个应用角色的新 scene（iPad 多窗口）。
    /// - Returns: true 表示已经发起请求；false 表示当前系统不支持该 API（调用方回落）。
    @objc(openScene:options:)
    public static func openScene(_ userActivity: NSUserActivity,
                                 options: UIScene.ActivationRequestOptions?) -> Bool {
        if #available(iOS 17.0, *) {
            let request = UISceneSessionActivationRequest(
                role: .windowApplication,
                userActivity: userActivity,
                options: options
            )
            UIApplication.shared.activateSceneSession(for: request) { error in
                NSLog("[ios] scene activation failed: %@", error.localizedDescription)
            }
            return true
        }
        return false
    }
}
