// v0.10.0：Kotlin ↔ libzilt.so 的 JNI 边界。
//
// Kotlin → Zig：nativeXxx（JNI_OnLoad 在 System.loadLibrary 时执行）
// Zig → Kotlin：evaluateJs / share / haptic / presentPicker / …（@JvmStatic）
package zilt.mobile

import android.app.Activity
import android.os.Handler
import android.os.Looper
import android.webkit.WebView

object Bridge {
    init {
        System.loadLibrary("zilt")
    }

    private val main = Handler(Looper.getMainLooper())

    @Volatile
    var activity: MainActivity? = null

    @Volatile
    var webView: WebView? = null

    // ---- Zig 侧实现（JNI 导出）----
    @JvmStatic
    external fun nativeStart(
        activity: Activity,
        webView: WebView,
        filesDir: String,
        appId: String,
    ): String?

    @JvmStatic
    external fun nativePostMessage(json: String)

    @JvmStatic
    external fun nativeOnPageFinished()

    @JvmStatic
    external fun nativeOnPickResult(json: String)

    @JvmStatic
    external fun nativeOnPermissionResult(kind: String, granted: Boolean)

    @JvmStatic
    external fun nativeOnLifecycle(event: String)

    @JvmStatic
    external fun nativeOnSafeArea(top: Int, right: Int, bottom: Int, left: Int)

    @JvmStatic
    external fun nativeOnOrientation(orientation: String)

    @JvmStatic
    external fun nativeOnTheme(dark: Boolean)

    @JvmStatic
    external fun nativeOnDeepLink(url: String)

    @JvmStatic
    external fun nativeOnBack()

    // ---- Zig 调用的 helper（全部经 main 线程）----
    @JvmStatic
    fun evaluateJs(script: String) {
        main.post { webView?.evaluateJavascript(script, null) }
    }

    @JvmStatic
    fun share(text: String, url: String, title: String) {
        activity?.share(text, url, title)
    }

    @JvmStatic
    fun haptic(style: String) {
        activity?.haptic(style)
    }

    @JvmStatic
    fun presentPicker(requestId: String, kind: String, multiple: Boolean) {
        activity?.presentPicker(requestId, kind, multiple)
    }

    @JvmStatic
    fun permissionStatus(kind: String): String = activity?.permissionStatus(kind) ?: "denied"

    @JvmStatic
    fun requestPermission(kind: String) {
        activity?.requestPermission(kind)
    }

    @JvmStatic
    fun clipboardRead(): String? = activity?.clipboardRead()

    @JvmStatic
    fun clipboardWrite(text: String) {
        activity?.clipboardWrite(text)
    }

    @JvmStatic
    fun notify(title: String, body: String) {
        activity?.notify(title, body)
    }

    @JvmStatic
    fun systemInfoJson(kind: String): String? = activity?.systemInfoJson(kind)

    @JvmStatic
    fun finishActivity() {
        main.post { activity?.finish() }
    }

    // ---- v0.10.3：Android Keystore 加密（store_encrypted）----
    @JvmStatic
    fun encrypt(value: String): String? = StoreCrypto.encrypt(value)

    @JvmStatic
    fun decrypt(value: String): String? = StoreCrypto.decrypt(value)
}
