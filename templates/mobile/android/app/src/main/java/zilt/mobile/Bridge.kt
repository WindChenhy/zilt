// v0.10.0：Kotlin ↔ libzilt.so 的 JNI 边界。
//
// Kotlin → Zig：nativeXxx（JNI_OnLoad 在 System.loadLibrary 时执行）
// Zig → Kotlin：evaluateJs / share / haptic / presentPicker / …（@JvmStatic）
package zilt.mobile

import android.app.Activity
import android.content.Intent
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.os.Handler
import android.os.Looper
import android.security.NetworkSecurityPolicy
import android.util.Base64
import android.webkit.WebView
import okhttp3.Call
import okhttp3.Callback
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.Buffer
import okio.ByteString
import okio.BufferedSink
import okio.ForwardingSink
import okio.buffer
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.util.concurrent.TimeUnit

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
        windowId: Int,
    ): String?

    @JvmStatic
    external fun nativePostMessage(windowId: Int, json: String)

    // v0.10.8：真实窗口尺寸（窗口注册表）
    @JvmStatic
    external fun nativeOnWindowSize(width: Int, height: Int)

    @JvmStatic
    external fun nativeOnPageFinished(windowId: Int)

    @JvmStatic
    external fun nativeOnPickResult(json: String)

    // v0.12.2：异步消息对话框结果（AlertDialog 回调 → Zig → mobileDialog 事件）
    @JvmStatic
    external fun nativeOnDialogResult(json: String)

    @JvmStatic
    external fun nativeOnPermissionResult(kind: String, granted: Boolean)

    @JvmStatic
    external fun nativeOnLifecycle(event: String)

    @JvmStatic
    external fun nativeOnWindowDestroyed(windowId: Int)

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

    // v0.10.7：定位结果（LocationManager 回调 → Zig → mobileLocation 事件）
    @JvmStatic
    external fun nativeOnLocationResult(json: String)

    // v0.10.7：生物识别结果（BiometricPrompt 回调 → Zig → mobileBiometric 事件）
    @JvmStatic
    external fun nativeOnBiometricResult(json: String)

    // v0.11.0：条码扫描 / NFC 结果（Kotlin → Zig → mobileBarcode / mobileNfc 事件）
    @JvmStatic
    external fun nativeOnBarcodeResult(json: String)

    @JvmStatic
    external fun nativeOnNfcResult(json: String)

    // v0.11.1：推送注册结果 / 收到推送 / token 刷新（Kotlin → Zig → pushNotification）
    @JvmStatic
    external fun nativeOnPushResult(json: String)

    @JvmStatic
    external fun nativeOnPushMessage(json: String)

    @JvmStatic
    external fun nativeOnPushToken(token: String)

    // v0.10.7：原生插件结果（Kotlin 插件 → Zig → nativePluginResult 事件）
    @JvmStatic
    external fun nativeOnNativePluginResult(requestId: String, ok: Boolean, json: String)

    // ---- v0.10.5：HTTP 结果回调（OkHttp 异步线程 → Zig → httpResponse/httpChunk/
    //      httpUploadProgress 事件）----
    @JvmStatic
    external fun nativeOnHttpResponse(json: String)

    @JvmStatic
    external fun nativeOnHttpChunk(json: String)

    @JvmStatic
    external fun nativeOnHttpProgress(json: String)

    // v0.12.1：WebSocket 事件（OkHttp 回调线程 → Zig → wsEvent）
    @JvmStatic
    external fun nativeOnWsEvent(json: String)

    // ---- Zig 调用的 helper（全部经 main 线程）----
    @JvmStatic
    fun evaluateJs(script: String) {
        main.post { webView?.evaluateJavascript(script, null) }
    }

    private val windows = LinkedHashMap<Int, WebView>()
    private val activities = LinkedHashMap<Int, MainActivity>()

    @JvmStatic
    fun registerWindow(id: Int, activity: MainActivity, view: WebView) {
        windows[id] = view
        activities[id] = activity
    }

    @JvmStatic
    fun unregisterWindow(id: Int) {
        windows.remove(id)
        activities.remove(id)
    }

    @JvmStatic
    fun evaluateJsForWindow(id: Int, script: String) {
        main.post { windows[id]?.evaluateJavascript(script, null) }
    }

    /** Zig window.create → 新 WindowActivity（v0.10.12：id 由 Zig 注册表分配/复用）。 */
    @JvmStatic
    fun spawnWindow(id: Int, url: String, title: String): String {
        val host = activity ?: return ""
        val intent = Intent(host, WindowActivity::class.java).apply {
            putExtra("ziltWindowId", id)
            putExtra("ziltUrl", url)
            putExtra("ziltTitle", title)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_MULTIPLE_TASK)
        }
        host.startActivity(intent)
        return id.toString()
    }

    @JvmStatic
    fun closeWindow(id: String) {
        activities[id.toIntOrNull() ?: return]?.finish()
    }


    @JvmStatic
    fun share(text: String, url: String, title: String) {
        activity?.share(text, url, title)
    }

    @JvmStatic
    fun haptic(style: String) {
        activity?.haptic(style)
    }

    /// v0.11.0：打开扫码页（CameraX + ML Kit）
    @JvmStatic
    fun presentBarcode(requestId: String, formatsJson: String) {
        activity?.presentBarcode(requestId, formatsJson)
    }

    /// v0.11.0：NFC NDEF 读写（前台 reader mode）
    @JvmStatic
    fun startNfc(requestId: String, mode: String, recordsJson: String) {
        activity?.startNfc(requestId, mode, recordsJson)
    }

    @JvmStatic
    fun presentPicker(requestId: String, kind: String, multiple: Boolean) {
        activity?.presentPicker(requestId, kind, multiple)
    }

    // v0.10.9：另存为 / 文件夹选择（结果同样走 nativeOnPickResult → mobilePick）
    @JvmStatic
    fun presentSave(requestId: String, sourcePath: String, suggestedName: String, mimeType: String) {
        activity?.presentSave(requestId, sourcePath, suggestedName, mimeType)
    }

    @JvmStatic
    fun presentPickFolder(requestId: String) {
        activity?.presentPickFolder(requestId)
    }

    // v0.12.2：异步消息对话框（AlertDialog）。返回 "ok" 或 "E:<原因>"：
    // 无宿主显式返回 E:NoDialogHost，Zig 侧映射 error.NoDialogHost 不挂起 Promise。
    // 按 windowId 路由到对应 Activity（probe 会先建第二窗口，全局 activity 可能已切换）。
    @Volatile
    var dialogAutoScript: String = ""

    @JvmStatic
    fun presentDialog(
        windowId: Int,
        requestId: String,
        action: String,
        title: String,
        text: String,
        okText: String,
        cancelText: String,
        defaultValue: String,
        placeholder: String,
        required: Boolean,
        maxLength: Int,
        trim: Boolean,
        destructive: Boolean,
    ): String {
        val host = activities[windowId] ?: activity ?: return "E:NoDialogHost"
        host.presentDialog(requestId, action, title, text, okText, cancelText, defaultValue, placeholder, required, maxLength, trim, destructive)
        return "ok"
    }

    /** v0.12.2：CI 自动响应脚本（intent extra ziltDialogAuto；普通启动为空串）。 */
    @JvmStatic
    fun dialogAuto(): String = dialogAutoScript

    // v0.10.7：单次定位（结果走 nativeOnLocationResult）
    @JvmStatic
    fun requestLocation(requestId: String) {
        activity?.requestLocation(requestId)
    }

    // v0.12.3：原生插件调用上下文（调用方 Activity / WebView + window_id + 主线程标记）
    class NativePluginContext(
        val windowId: Int,
        val activity: Activity?,
        val webView: WebView?,
        val mainThread: Boolean,
    ) {
        fun toJson(): JSONObject = JSONObject()
            .put("windowId", windowId)
            .put("hasActivity", activity != null)
            .put("hasWebView", webView != null)
            .put("mainThread", mainThread)
            .put("platform", "android")
    }

    // v0.10.7：原生插件注册表（应用在启动时注册；同一进程，无沙箱）
    interface NativePlugin {
        val name: String
        val commands: List<String>
        fun invoke(command: String, argsJson: String): String

        /** v0.12.3：携带窗口上下文的回调；旧插件只实现 invoke 时由默认实现兜底（兼容 shim）。 */
        fun invokeWithContext(ctx: NativePluginContext, command: String, argsJson: String): String =
            invoke(command, argsJson)
    }

    private val nativePlugins = LinkedHashMap<String, NativePlugin>()

    @JvmStatic
    fun registerNativePlugin(plugin: NativePlugin) {
        nativePlugins[plugin.name] = plugin
    }

    @JvmStatic
    fun nativePluginsList(): String {
        val arr = org.json.JSONArray()
        for (p in nativePlugins.values) {
            arr.put(
                JSONObject()
                    .put("name", p.name)
                    .put("commands", org.json.JSONArray(p.commands)),
            )
        }
        return arr.toString()
    }

    private fun isMainThread(): Boolean = Looper.myLooper() == Looper.getMainLooper()

    /** v0.10.7 旧签名兼容 shim：无 window_id 时回落到当前 Activity/WebView。 */
    @JvmStatic
    fun invokeNativePlugin(plugin: String, command: String, argsJson: String, requestId: String) {
        invokeNativePluginWithContext(plugin, command, argsJson, requestId, 0)
    }

    /** v0.12.3：按调用 webview 的 window_id 取上下文并在主线程派发。 */
    @JvmStatic
    fun invokeNativePluginWithContext(
        plugin: String,
        command: String,
        argsJson: String,
        requestId: String,
        windowId: Int,
    ) {
        val work = Runnable {
            val onMain = isMainThread()
            val act = activities[windowId] ?: if (windowId <= 0) activity else null
            val wv = windows[windowId] ?: if (windowId <= 0) webView else null
            val resolvedId = if (windowId > 0) {
                windowId
            } else {
                activities.entries.firstOrNull { it.value === act }?.key ?: 0
            }
            val ctx = NativePluginContext(resolvedId, act, wv, onMain)
            val p = nativePlugins[plugin]
            if (p == null) {
                nativeOnNativePluginResult(requestId, false, "UnknownPlugin")
                return@Runnable
            }
            if (!p.commands.contains(command)) {
                nativeOnNativePluginResult(requestId, false, "UnknownCommand")
                return@Runnable
            }
            try {
                nativeOnNativePluginResult(requestId, true, p.invokeWithContext(ctx, command, argsJson))
            } catch (e: Exception) {
                nativeOnNativePluginResult(requestId, false, e.message ?: e.javaClass.simpleName)
            }
        }
        if (isMainThread()) work.run() else main.post(work)
    }

    // v0.10.7：生物识别（结果走 nativeOnBiometricResult）
    @JvmStatic
    fun biometricStatus(): String = activity?.biometricStatus() ?: "{\"available\":false,\"type\":\"none\",\"deviceCredential\":false}"

    // v0.10.9：allowDeviceCredential=true 允许回退到设备密码/图案
    @JvmStatic
    fun authenticateBiometric(requestId: String, reason: String, allowDeviceCredential: Boolean) {
        activity?.authenticateBiometric(requestId, reason, allowDeviceCredential)
    }

    @JvmStatic
    fun permissionStatus(kind: String): String = activity?.permissionStatus(kind) ?: "denied"

    @JvmStatic
    fun requestPermission(kind: String) {
        activity?.requestPermission(kind)
    }

    // ---- v0.11.1：远程推送（FCM）----
    @Volatile
    var pushForeground: String = "banner"

    @Volatile
    var isForeground: Boolean = false

    @JvmStatic
    fun requestPushRegister(requestId: String, foreground: String) {
        activity?.requestPushRegister(requestId, foreground)
    }

    /// 前台推送展示（MessagingService 在 isForeground + policy=banner 时调用）
    @JvmStatic
    fun showPushNotification(title: String, body: String) {
        val ctx = activity?.applicationContext ?: return
        val manager = ctx.getSystemService(android.app.NotificationManager::class.java) ?: return
        val channel = android.app.NotificationChannel(
            "zilt_push",
            "Zilt Push",
            android.app.NotificationManager.IMPORTANCE_DEFAULT,
        )
        manager.createNotificationChannel(channel)
        val notif = androidx.core.app.NotificationCompat.Builder(ctx, "zilt_push")
            .setContentTitle(title.ifEmpty { "Zilt" })
            .setContentText(body)
            .setSmallIcon(ctx.applicationInfo.icon)
            .setAutoCancel(true)
            .build()
        manager.notify(System.currentTimeMillis().toInt(), notif)
    }

    @JvmStatic
    fun clipboardRead(): String? = activity?.clipboardRead()

    @JvmStatic
    fun clipboardWrite(text: String) {
        activity?.clipboardWrite(text)
    }

    // v0.10.9：剪贴板多格式（html / files）。files 写入返回 "ok" / "error:<原因>"。
    @JvmStatic
    fun clipboardReadHtml(): String? = activity?.clipboardReadHtml()

    @JvmStatic
    fun clipboardReadFiles(): String? = activity?.clipboardReadFiles()

    @JvmStatic
    fun clipboardWriteHtml(html: String) {
        activity?.clipboardWriteHtml(html)
    }

    @JvmStatic
    fun clipboardWriteFiles(json: String): String =
        activity?.clipboardWriteFiles(json) ?: "error:ClipboardUnavailable"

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

    // ---- v0.10.5：HTTP（OkHttp 异步；Zig 侧已做 ACL / 明文预检 / 请求构造）----
    //
    // 选 OkHttp 而非 HttpURLConnection（D-0.10-9）：OkHttp 有 CertificatePinner 与
    // 拦截器，需要 pinning 的应用可在原生层自行实现；Zilt 不抽象 pinning。
    // `insecure_tls` 在 Zig 侧直接拒绝（InsecureTlsUnsupported）——移动端 TLS 信任链
    // 归系统，绕过校验等于削弱平台安全策略。

    private val baseHttp: OkHttpClient by lazy { OkHttpClient.Builder().build() }

    /** v0.10.5：HTTP 冒烟探针 URL（CI 通过 intent extra 传入；未传则不跑探针，
     *  生产构建不会因此发网络请求）。 */
    @JvmStatic
    fun httpProbeUrl(): String? = activity?.intent?.getStringExtra("ziltHttpProbeUrl")

    /** 明文预检：平台是否允许该 host 走 cleartext（API 23+；minSdk 26）。
     *  返回 String 而非 Boolean，避免 JNI 侧拆箱。 */
    @JvmStatic
    fun cleartextPermitted(host: String): String =
        if (NetworkSecurityPolicy.getInstance().isCleartextTrafficPermitted(host)) "true" else "false"

    private fun httpError(id: Long, err: String): String =
        JSONObject().put("id", id).put("status", 0).put("err", err).toString()

    /** Zig → Kotlin：派发一次 HTTP 请求。返回 "ok" 表示已入队（结果走 nativeOnHttp*），
     *  否则返回 "error:<原因>"（Zig 侧转成 HttpDispatchFailed）。 */
    @JvmStatic
    fun httpRequest(json: String): String {
        val req = try {
            JSONObject(json)
        } catch (e: Exception) {
            return "error:InvalidJson"
        }
        val id = req.optLong("id", 0L)
        val url = req.optString("url", "")
        if (url.isEmpty()) {
            nativeOnHttpResponse(httpError(id, "InvalidUrl"))
            return "error:InvalidUrl"
        }
        val method = req.optString("method", "GET").uppercase()
        val timeoutMs = req.optLong("timeoutMs", 30_000L).coerceAtLeast(1L)
        val follow = req.optBoolean("followRedirects", true)
        val stream = req.optBoolean("stream", false)
        val uploadProgress = req.optBoolean("uploadProgress", false)

        val builder = Request.Builder().url(url)
        val headers = req.optJSONArray("headers")
        if (headers != null) {
            for (i in 0 until headers.length()) {
                val h = headers.getJSONObject(i)
                val name = h.optString("name", "")
                if (name.isEmpty()) continue
                builder.addHeader(name, h.optString("value", ""))
            }
        }

        val bodyB64 = if (req.isNull("bodyBase64")) "" else req.optString("bodyBase64", "")
        val contentType = if (req.isNull("contentType")) "" else req.optString("contentType", "")
        val media = if (contentType.isEmpty()) null else contentType.toMediaTypeOrNull()
        val body: RequestBody? = when {
            bodyB64.isNotEmpty() -> {
                val bytes = Base64.decode(bodyB64, Base64.DEFAULT)
                val base = bytes.toRequestBody(media)
                if (uploadProgress) ProgressBody(base, id) else base
            }
            // 需要 body 的方法补空体，避免服务端 411
            method == "POST" || method == "PUT" || method == "PATCH" ->
                ByteArray(0).toRequestBody(media)
            else -> null
        }
        builder.method(method, body)

        val client = baseHttp.newBuilder()
            .followRedirects(follow)
            .followSslRedirects(follow)
            .callTimeout(timeoutMs, TimeUnit.MILLISECONDS)
            .connectTimeout(timeoutMs, TimeUnit.MILLISECONDS)
            .readTimeout(timeoutMs, TimeUnit.MILLISECONDS)
            .writeTimeout(timeoutMs, TimeUnit.MILLISECONDS)
            .build()

        client.newCall(builder.build()).enqueue(object : Callback {
            override fun onFailure(call: Call, e: IOException) {
                nativeOnHttpResponse(httpError(id, e.javaClass.simpleName))
            }

            override fun onResponse(call: Call, response: Response) {
                response.use { r ->
                    val status = r.code
                    try {
                        if (stream) {
                            // 流式：边读边发 httpChunk（base64），httpResponse 的 body 为空
                            val source = r.body?.source()
                            val buf = ByteArray(8 * 1024)
                            var seq = 0L
                            while (true) {
                                val n = source?.read(buf) ?: -1
                                if (n <= 0) break
                                val b64 = Base64.encodeToString(buf, 0, n, Base64.NO_WRAP)
                                nativeOnHttpChunk(
                                    JSONObject().put("id", id).put("seq", seq).put("data", b64).toString(),
                                )
                                seq++
                            }
                            nativeOnHttpResponse(
                                JSONObject().put("id", id).put("status", status).toString(),
                            )
                        } else {
                            val bytes = r.body?.bytes() ?: ByteArray(0)
                            val b64 = Base64.encodeToString(bytes, Base64.NO_WRAP)
                            nativeOnHttpResponse(
                                JSONObject()
                                    .put("id", id)
                                    .put("status", status)
                                    .put("bodyBase64", b64)
                                    .toString(),
                            )
                        }
                    } catch (e: Exception) {
                        nativeOnHttpResponse(httpError(id, e.javaClass.simpleName))
                    }
                }
            }
        })
        return "ok"
    }

    // ---- v0.12.1：WebSocket（OkHttp WebSocket；Zig 侧做 ACL / 明文预检 / 事件映射）----
    // 系统信任链与 TLS 由 OkHttp/Android 平台负责；`insecure_tls` 在 Zig 侧直接拒绝。
    private val baseWs: OkHttpClient by lazy { OkHttpClient.Builder().build() }
    private val wsClients = LinkedHashMap<Long, WebSocket>()
    private val wsLock = Any()

    private fun wsEmit(id: Long, kind: String, data: String, binary: Boolean, code: Int, err: String) {
        nativeOnWsEvent(
            JSONObject()
                .put("id", id)
                .put("kind", kind)
                .put("data", data)
                .put("binary", binary)
                .put("code", code)
                .put("err", err)
                .toString(),
        )
    }

    /** Zig → Kotlin：建立 WebSocket 连接（异步 open/message/close/error 走 nativeOnWsEvent）。
     *  返回 "ok" 或 "E:<原因>"。 */
    @JvmStatic
    fun wsConnect(json: String): String {
        return try {
            val req = JSONObject(json)
            val id = req.optLong("id", 0L)
            val url = req.optString("url", "")
            if (url.isEmpty()) return "E:InvalidUrl"
            val builder = Request.Builder().url(url)
            val headers = req.optString("headers", "")
            for (line in headers.split("\n")) {
                val colon = line.indexOf(':')
                if (colon <= 0) continue
                val name = line.substring(0, colon).trim()
                val value = line.substring(colon + 1).trim()
                if (name.isNotEmpty()) builder.header(name, value)
            }
            val ws = baseWs.newWebSocket(
                builder.build(),
                object : WebSocketListener() {
                    override fun onOpen(webSocket: WebSocket, response: Response) {
                        wsEmit(id, "open", "", false, 0, "")
                    }

                    override fun onMessage(webSocket: WebSocket, text: String) {
                        wsEmit(id, "message", text, false, 0, "")
                    }

                    override fun onMessage(webSocket: WebSocket, bytes: ByteString) {
                        wsEmit(
                            id, "message",
                            Base64.encodeToString(bytes.toByteArray(), Base64.NO_WRAP), true, 0, "",
                        )
                    }

                    override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                        // 对端发起关闭：回 close 帧，onClosed 统一发 close 事件
                        webSocket.close(code, reason)
                    }

                    override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                        synchronized(wsLock) { wsClients.remove(id) }
                        wsEmit(id, "close", reason, false, code, "")
                    }

                    override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                        synchronized(wsLock) { wsClients.remove(id) }
                        wsEmit(
                            id, "error", "", false, 0,
                            t.javaClass.simpleName + ": " + (t.message ?: ""),
                        )
                    }
                },
            )
            synchronized(wsLock) { wsClients[id] = ws }
            "ok"
        } catch (e: Throwable) {
            "E:" + (e.message ?: e.javaClass.simpleName)
        }
    }

    @JvmStatic
    fun wsSend(id: Long, text: String): String {
        val ws = synchronized(wsLock) { wsClients[id] } ?: return "E:NotFound"
        return if (ws.send(text)) "ok" else "E:SendFailed"
    }

    @JvmStatic
    fun wsClose(id: Long, code: Int, reason: String): String {
        val ws = synchronized(wsLock) { wsClients[id] } ?: return "E:NotFound"
        return if (ws.close(code, reason)) "ok" else "E:CloseFailed"
    }

    /** 上传进度：包一层计数 Sink，~10Hz 节流回调 nativeOnHttpProgress
     *  （与 Windows WinHTTP 的节流粒度对齐；结束必发一帧 written == total）。 */
    private class ProgressBody(
        private val delegate: RequestBody,
        private val id: Long,
    ) : RequestBody() {
        override fun contentType() = delegate.contentType()

        override fun contentLength() = delegate.contentLength()

        override fun writeTo(sink: BufferedSink) {
            val total = contentLength()
            var last = 0L
            var written = 0L
            val counting = object : ForwardingSink(sink) {
                override fun write(source: Buffer, byteCount: Long) {
                    super.write(source, byteCount)
                    written += byteCount
                    val now = System.currentTimeMillis()
                    if (now - last >= 100) {
                        last = now
                        nativeOnHttpProgress(
                            JSONObject()
                                .put("id", id)
                                .put("written", written)
                                .put("total", if (total >= 0) total else written)
                                .toString(),
                        )
                    }
                }
            }
            val buffered = counting.buffer()
            delegate.writeTo(buffered)
            buffered.flush()
            val finalTotal = if (total >= 0) total else written
            nativeOnHttpProgress(
                JSONObject().put("id", id).put("written", finalTotal).put("total", finalTotal).toString(),
            )
        }
    }

    // ---- v0.12.0：SQLite（android.database.sqlite；零新依赖）----
    // 参数以 JSON 传入（[{kind:'text'|'int'|'real'|'nul', ...}]），错误以 "E:" 前缀
    // 回传，Zig 侧统一映射 SqliteFailed；query 返回行集 JSON 数组，execute 返回
    // {changes,last_id}（与桌面 sqlite_ffi 同形）。
    private fun sqliteScalarLong(db: SQLiteDatabase, sql: String): Long {
        db.rawQuery(sql, null).use { c ->
            return if (c.moveToFirst() && !c.isNull(0)) c.getLong(0) else 0L
        }
    }

    @JvmStatic
    fun sqlExec(dbPath: String, sql: String, paramsJson: String, wantRows: Boolean): String {
        return try {
            val params = JSONArray(paramsJson)
            val db = SQLiteDatabase.openDatabase(
                dbPath,
                null,
                SQLiteDatabase.OPEN_READWRITE or SQLiteDatabase.CREATE_IF_NECESSARY,
            )
            try {
                if (!wantRows) {
                    val bindArgs = arrayOfNulls<Any>(params.length())
                    for (i in 0 until params.length()) {
                        val p = params.optJSONObject(i)
                        bindArgs[i] = when (p?.optString("kind") ?: "nul") {
                            "int" -> p?.optLong("int", 0L) ?: 0L
                            "real" -> p?.optDouble("real", 0.0) ?: 0.0
                            "text" -> p?.optString("text", "") ?: ""
                            else -> null
                        }
                    }
                    db.execSQL(sql, bindArgs)
                    JSONObject()
                        .put("changes", sqliteScalarLong(db, "SELECT changes()"))
                        .put("last_id", sqliteScalarLong(db, "SELECT last_insert_rowid()"))
                        .toString()
                } else {
                    val selectionArgs = arrayOfNulls<String>(params.length())
                    for (i in 0 until params.length()) {
                        val p = params.optJSONObject(i)
                        selectionArgs[i] = when (p?.optString("kind") ?: "nul") {
                            "int" -> (p?.optLong("int", 0L) ?: 0L).toString()
                            "real" -> (p?.optDouble("real", 0.0) ?: 0.0).toString()
                            "text" -> p?.optString("text", "") ?: ""
                            else -> null
                        }
                    }
                    val rows = JSONArray()
                    db.rawQuery(sql, selectionArgs).use { c ->
                        while (c.moveToNext()) {
                            val row = JSONObject()
                            for (i in 0 until c.columnCount) {
                                val name = c.getColumnName(i)
                                when (c.getType(i)) {
                                    Cursor.FIELD_TYPE_INTEGER -> row.put(name, c.getLong(i))
                                    Cursor.FIELD_TYPE_FLOAT -> row.put(name, c.getDouble(i))
                                    Cursor.FIELD_TYPE_STRING -> row.put(name, c.getString(i))
                                    else -> row.put(name, JSONObject.NULL)
                                }
                            }
                            rows.put(row)
                        }
                    }
                    rows.toString()
                }
            } finally {
                db.close()
            }
        } catch (e: Throwable) {
            "E:" + (e.message ?: e.javaClass.simpleName)
        }
    }

    @JvmStatic
    fun sqlMigrate(dbPath: String, statementsJson: String, version: Int): String {
        return try {
            val stmts = JSONArray(statementsJson)
            val db = SQLiteDatabase.openDatabase(
                dbPath,
                null,
                SQLiteDatabase.OPEN_READWRITE or SQLiteDatabase.CREATE_IF_NECESSARY,
            )
            try {
                db.beginTransaction()
                try {
                    for (i in 0 until stmts.length()) {
                        db.execSQL(stmts.getString(i))
                    }
                    db.execSQL("PRAGMA user_version = $version")
                    db.setTransactionSuccessful()
                } finally {
                    db.endTransaction()
                }
            } finally {
                db.close()
            }
            "OK"
        } catch (e: Throwable) {
            "E:" + (e.message ?: e.javaClass.simpleName)
        }
    }
}
