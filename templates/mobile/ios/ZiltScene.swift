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

// ---------------------------------------------------------------------------
// v0.12.1：移动端 WebSocket（NSURLSessionWebSocketTask）。
// Zig 侧 `platform/ios/ws_bridge.zig` 通过 ObjC class 方法连接/发送/关闭；事件经
// `zilt_ios_ws_event` 回传（与桌面 wsEvent 载荷同形：id/kind/data/binary/code/err）。
// delegateQueue 用主队列：回调与 Zig 事件投递都在主线程，避免跨线程操作 WKWebView。
// ---------------------------------------------------------------------------

@_silgen_name("zilt_ios_ws_event")
private func ziltIosWsEvent(
    _ id: Int64,
    _ kind: UnsafePointer<CChar>,
    _ data: UnsafePointer<CChar>?,
    _ binary: Int32,
    _ code: Int32,
    _ err: UnsafePointer<CChar>?
)

@objc(ZiltWebSocketHub)
public final class ZiltWebSocketHub: NSObject {
    fileprivate struct CloseInfo {
        let code: Int32
        let reason: String
    }

    private static let lock = NSLock()
    private static var sessions: [Int64: URLSession] = [:]
    private static var tasks: [Int64: URLSessionWebSocketTask] = [:]
    private static var delegates: [Int64: ZiltWsDelegate] = [:]
    private static var closing: [Int64: CloseInfo] = [:]

    @objc(connectId:url:headers:)
    public static func connect(id: Int64, url: String, headers: String) -> Bool {
        guard let u = URL(string: url),
              let scheme = u.scheme?.lowercased(),
              scheme == "ws" || scheme == "wss"
        else { return false }

        var req = URLRequest(url: u)
        for raw in headers.split(separator: "\n") {
            guard let colon = raw.firstIndex(of: ":") else { continue }
            let name = raw[..<colon].trimmingCharacters(in: .whitespaces)
            let value = raw[raw.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !name.isEmpty {
                req.addValue(value, forHTTPHeaderField: name)
            }
        }

        let delegate = ZiltWsDelegate(id: id)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: .main)
        let task = session.webSocketTask(with: req)
        lock.lock()
        sessions[id] = session
        tasks[id] = task
        delegates[id] = delegate
        closing.removeValue(forKey: id)
        lock.unlock()
        task.resume()
        receive(id: id)
        return true
    }

    @objc(sendId:text:)
    public static func send(id: Int64, text: String) -> Bool {
        lock.lock()
        let task = tasks[id]
        lock.unlock()
        guard let task = task else { return false }
        task.send(.string(text)) { error in
            guard let error = error else { return }
            let (existed, _) = finish(id: id)
            if existed {
                emit(id, "error", "", 0, 0, error.localizedDescription)
            }
        }
        return true
    }

    @objc(closeId:code:reason:)
    public static func close(id: Int64, code: Int32, reason: String) -> Bool {
        lock.lock()
        let task = tasks[id]
        if task != nil {
            closing[id] = CloseInfo(code: code, reason: reason)
        }
        lock.unlock()
        guard let task = task else { return false }
        let c = URLSessionWebSocketTask.CloseCode(rawValue: Int(code)) ?? .normalClosure
        task.cancel(with: c, reason: reason.data(using: .utf8))
        return true
    }

    fileprivate static func receive(id: Int64) {
        lock.lock()
        let task = tasks[id]
        lock.unlock()
        guard let task = task else { return }
        task.receive { result in
            switch result {
            case .success(let message):
                switch message {
                case .string(let text):
                    emit(id, "message", text)
                case .data(let data):
                    emit(id, "message", data.base64EncodedString(), 1)
                @unknown default:
                    break
                }
                receive(id: id)
            case .failure(let error):
                let (existed, _) = finish(id: id)
                if existed {
                    emit(id, "error", "", 0, 0, error.localizedDescription)
                }
            }
        }
    }

    /// 取走并清理连接状态；仅第一次调用返回 existed=true（防 close/complete 重复事件）。
    fileprivate static func finish(id: Int64) -> (Bool, CloseInfo?) {
        lock.lock()
        let existed = tasks[id] != nil
        let session = sessions.removeValue(forKey: id)
        tasks.removeValue(forKey: id)
        delegates.removeValue(forKey: id)
        let info = closing.removeValue(forKey: id)
        lock.unlock()
        session?.invalidateAndCancel()
        return (existed, info)
    }

    fileprivate static func emit(
        _ id: Int64,
        _ kind: String,
        _ data: String = "",
        _ binary: Int32 = 0,
        _ code: Int32 = 0,
        _ err: String? = nil
    ) {
        let block = {
            kind.withCString { k in
                data.withCString { d in
                    if let e = err {
                        e.withCString { ep in
                            ziltIosWsEvent(id, k, d, binary, code, ep)
                        }
                    } else {
                        ziltIosWsEvent(id, k, d, binary, code, nil)
                    }
                }
            }
        }
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }
}

private final class ZiltWsDelegate: NSObject, URLSessionWebSocketDelegate {
    let id: Int64

    init(id: Int64) {
        self.id = id
        super.init()
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        ZiltWebSocketHub.emit(id, "open")
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        let (existed, _) = ZiltWebSocketHub.finish(id: id)
        guard existed else { return }
        let reasonText = reason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        ZiltWebSocketHub.emit(id, "close", reasonText, 0, Int32(closeCode.rawValue))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (existed, info) = ZiltWebSocketHub.finish(id: id)
        guard existed else { return }
        if let info = info {
            ZiltWebSocketHub.emit(id, "close", info.reason, 0, info.code)
            return
        }
        if let error = error {
            ZiltWebSocketHub.emit(id, "error", "", 0, 0, error.localizedDescription)
        } else {
            ZiltWebSocketHub.emit(id, "close", "", 0, 1000)
        }
    }
}
