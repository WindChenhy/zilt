// v0.11.1：FCM 消息接收 / token 刷新（模板默认不绑定 google-services.json，
// 未配置 Firebase 时本服务不会被实例化；应用接入 Firebase 后消息经 Zig →
// `pushNotification` 事件，前台是否弹系统通知由 push.register({foreground}) 决定）。
package zilt.mobile

import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import org.json.JSONObject

class ZiltMessagingService : FirebaseMessagingService() {
    override fun onNewToken(token: String) {
        Bridge.nativeOnPushToken(token)
    }

    override fun onMessageReceived(message: RemoteMessage) {
        val title = message.notification?.title ?: message.data["title"] ?: ""
        val body = message.notification?.body ?: message.data["body"] ?: ""
        val data = JSONObject()
        for ((k, v) in message.data) data.put(k, v)
        val json = JSONObject()
            .put("kind", "message")
            .put("platform", "android")
            .put("title", title)
            .put("body", body)
            .put("data", data)
            .toString()
        Bridge.nativeOnPushMessage(json)
        if (Bridge.isForeground && Bridge.pushForeground != "none") {
            Bridge.showPushNotification(title, body)
        }
    }
}
