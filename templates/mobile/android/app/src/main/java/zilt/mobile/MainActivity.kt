// v0.10.0：Zilt Android 单窗口 Activity。
//
// 职责：创建 WebView + WebViewAssetLoader（https://zilt.app → assets/zilt）、
// 注入 document-start runtime、桥接 JNI、系统集成（分享/SAF/通知/权限/
// Keystore/剪贴板/触觉/设备信息/深链）与生命周期事件。
//
// 应用逻辑（IPC 分发、命令、store）全部在 libzilt.so；本文件不执行业务命令。
package zilt.mobile

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.AlertDialog
import android.app.KeyguardManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.nfc.NdefMessage
import android.nfc.NdefRecord
import android.nfc.NfcAdapter
import android.nfc.tech.Ndef
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Color
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.os.VibrationEffect
import android.os.Vibrator
import android.provider.OpenableColumns
import android.text.InputFilter
import android.util.Log
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.EditText
import android.widget.FrameLayout
import androidx.fragment.app.FragmentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.webkit.WebMessageCompat
import androidx.webkit.WebViewAssetLoader
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.webkit.JavaScriptReplyProxy
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream

open class MainActivity : FragmentActivity() {
    companion object {
        private const val TAG = "Zilt"
        private const val ORIGIN = "https://zilt.app"
        private const val START_URL = "$ORIGIN/index.html"
        private const val CHANNEL_ID = "zilt"
    }

    private lateinit var webView: WebView
    // v0.11.5：预测性返回——仅在有 Web 历史时启用返回回调，首屏交系统处理
    // （Android 13+ 手势预测动画；Android 15 / targetSdk 35 默认启用）。
    private var backCallback: OnBackPressedCallback? = null
    private var windowId: Int = 1
    private lateinit var assetLoader: WebViewAssetLoader
    @Volatile
    private var bootJs: String = ""
    @Volatile
    private var injectInHtml: Boolean = true

    // picker（SAF）状态；pick / save / pickFolder 共用同一 pending 槽位（单飞）
    private var pendingPickId: String? = null
    // v0.10.9：save 的源文件（弹窗期间保留）
    private var pendingSaveSource: String? = null
    private var pickSeq: Long = 0
    // v0.12.2：异步消息对话框（单飞；结果经 Bridge.nativeOnDialogResult → mobileDialog 事件）
    private var pendingDialogId: String? = null
    private var activeDialog: AlertDialog? = null
    private var dialogAutoIndex: Int = 0
    private var lastDeepLink: String? = null
    private var lastDeepLinkAt: Long = 0

    // 权限请求状态
    private var pendingPermissionKind: String? = null
    // v0.11.1：推送注册在途请求（单飞；权限弹窗返回后继续取 FCM token）
    private var pendingPushRequestId: String? = null

    // v0.10.7：定位状态
    private var pendingLocationId: String? = null
    private var locationListener: LocationListener? = null
    private var locationTimeout: Runnable? = null
    private val locationHandler = Handler(Looper.getMainLooper())

    private val pickDocument = registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        finishPick(listOfNotNull(uri))
    }
    private val pickDocuments = registerForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        finishPick(uris)
    }
    private val pickImage = registerForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        finishPick(listOfNotNull(uri))
    }
    private val pickImages = registerForActivityResult(ActivityResultContracts.GetMultipleContents()) { uris ->
        finishPick(uris)
    }
    // v0.10.9：另存为（ACTION_CREATE_DOCUMENT）/ 文件夹选择（ACTION_OPEN_DOCUMENT_TREE）。
    // 结果同样走 Bridge.nativeOnPickResult → `mobilePick` 事件（不新增事件名）。
    private val createDocument = registerForActivityResult(
        ActivityResultContracts.StartActivityForResult(),
    ) { result ->
        finishSave(result.resultCode, result.data?.data)
    }
    private val openDocumentTree = registerForActivityResult(
        ActivityResultContracts.StartActivityForResult(),
    ) { result ->
        finishPickFolder(result.resultCode, result.data?.data)
    }
    // v0.11.0：条码扫描页结果（相机是独立 Activity，扫码页只回 value/format 或 error）
    private var barcodeRequestId: String? = null
    private val scanBarcode = registerForActivityResult(
        ActivityResultContracts.StartActivityForResult(),
    ) { result ->
        val rid = barcodeRequestId ?: ""
        barcodeRequestId = null
        val data = result.data
        val json = if (result.resultCode == RESULT_OK && data != null) {
            JSONObject()
                .put("requestId", rid)
                .put("ok", true)
                .put("value", data.getStringExtra("value") ?: "")
                .put("format", data.getStringExtra("format") ?: "")
                .toString()
        } else {
            val err = data?.getStringExtra("error")
            JSONObject()
                .put("requestId", rid)
                .put("ok", false)
                .put("cancelled", err == null)
                .apply { if (err != null) put("error", err) }
                .toString()
        }
        Bridge.nativeOnBarcodeResult(json)
    }

    private val requestPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { granted ->
        val kind = pendingPermissionKind
        pendingPermissionKind = null
        if (kind != null) Bridge.nativeOnPermissionResult(kind, granted)
        if (kind == "location") {
            val rid = pendingLocationId
            pendingLocationId = null
            if (rid != null) {
                if (granted) startLocation(rid)
                else Bridge.nativeOnLocationResult(locationError(rid, "PermissionDenied"))
            }
        }
        if (kind == "notifications" && pendingPushRequestId != null) {
            if (granted) {
                continuePushRegister()
            } else {
                val rid = pendingPushRequestId
                pendingPushRequestId = null
                emitPushRegistration(rid, false, null, permissionStatus("notifications"), "PushPermissionDenied")
            }
        }
    }

    private fun syncBackCallback() {
        backCallback?.isEnabled = webView.canGoBack()
    }

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        windowId = intent.getIntExtra("ziltWindowId", 1)
        Bridge.activity = this
        // v0.12.2：主窗口 intent 携带的 CI 自动响应脚本（子窗口 intent 不带该 extra，不覆盖）
        intent.getStringExtra("ziltDialogAuto")?.let { if (it.isNotEmpty()) Bridge.dialogAutoScript = it }
        // v0.10.7：原生插件示例（echo 原样回显 args）
        // v0.12.3：demoNative 走新上下文回调（附带 ctx 供 CI 断言 windowId/Activity/主线程）；
        // legacyNative 只实现旧 invoke 签名，验证接口默认兼容 shim。
        Bridge.registerNativePlugin(object : Bridge.NativePlugin {
            override val name = "demoNative"
            override val commands = listOf("echo")
            override fun invoke(command: String, argsJson: String): String = argsJson
            override fun invokeWithContext(ctx: Bridge.NativePluginContext, command: String, argsJson: String): String {
                val obj = try {
                    JSONObject(argsJson)
                } catch (e: Exception) {
                    JSONObject().put("args", argsJson)
                }
                obj.put("ctx", ctx.toJson())
                return obj.toString()
            }
        })
        Bridge.registerNativePlugin(object : Bridge.NativePlugin {
            override val name = "legacyNative"
            override val commands = listOf("echo")
            override fun invoke(command: String, argsJson: String): String = argsJson
        })

        WindowCompat.setDecorFitsSystemWindows(window, false)
        @Suppress("DEPRECATION")
        window.statusBarColor = Color.TRANSPARENT
        @Suppress("DEPRECATION")
        window.navigationBarColor = Color.TRANSPARENT
        if (Build.VERSION.SDK_INT >= 29) {
            window.isNavigationBarContrastEnforced = false
        }
        applySystemBarIcons(isDark(resources.configuration))

        webView = WebView(this)
        setContentView(webView)
        Bridge.webView = webView
        Bridge.registerWindow(windowId, this, webView)
        webView.post { Bridge.nativeOnWindowSize(webView.width, webView.height) }

        val settings = webView.settings
        settings.javaScriptEnabled = true
        settings.domStorageEnabled = true
        settings.databaseEnabled = true
        settings.mediaPlaybackRequiresUserGesture = false
        settings.javaScriptCanOpenWindowsAutomatically = false
        settings.allowFileAccess = false
        settings.allowContentAccess = false
        settings.mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
        settings.setGeolocationEnabled(false)
        if (Build.VERSION.SDK_INT >= 26) settings.safeBrowsingEnabled = true
        WebView.setWebContentsDebuggingEnabled(BuildConfig.DEBUG)

        assetLoader = WebViewAssetLoader.Builder()
            .setDomain("zilt.app")
            .addPathHandler("/", ZiltAssetHandler())
            .build()

        webView.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(
                view: WebView,
                request: WebResourceRequest,
            ): WebResourceResponse? {
                val url = request.url
                if (url.scheme == "https" && url.host == "zilt.app") {
                    return assetLoader.shouldInterceptRequest(url)
                }
                return null
            }

            override fun shouldOverrideUrlLoading(
                view: WebView,
                request: WebResourceRequest,
            ): Boolean {
                val url = request.url
                if (url.scheme == "https" && url.host == "zilt.app") return false
                openExternal(url)
                return true
            }

            override fun doUpdateVisitedHistory(view: WebView, url: String, isReload: Boolean) {
                syncBackCallback()
            }

            override fun onPageFinished(view: WebView, url: String) {
                Log.i(TAG, "[android] page finished $url")
                syncBackCallback()
                Bridge.nativeOnPageFinished(windowId)
            }

            override fun onReceivedError(
                view: WebView,
                request: WebResourceRequest,
                error: android.webkit.WebResourceError,
            ) {
                if (request.isForMainFrame) {
                    Log.w(TAG, "[android] main frame error ${error.errorCode} ${error.description}")
                }
            }
        }

        // WebMessageListener（现代 WebView）+ addJavascriptInterface（兜底）。
        // 两者最终都进 nativePostMessage；runtime shim 优先用 ziltWebView。
        if (WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) {
            WebViewCompat.addWebMessageListener(
                webView,
                "ziltWebView",
                setOf(ORIGIN),
                object : WebViewCompat.WebMessageListener {
                    override fun onPostMessage(
                        view: WebView,
                        message: WebMessageCompat,
                        sourceOrigin: Uri,
                        isMainFrame: Boolean,
                        replyProxy: JavaScriptReplyProxy,
                    ) {
                        if (!isMainFrame) return
                        message.data?.let { Bridge.nativePostMessage(windowId, it) }
                    }
                },
            )
        }
        @Suppress("DEPRECATION")
        webView.addJavascriptInterface(BridgeInterface(), "ziltAndroid")

        // 安全区 / 键盘：padding 到 systemBars + displayCutout + ime
        ViewCompat.setOnApplyWindowInsetsListener(webView) { view, insets ->
            val bars = insets.getInsets(
                WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout(),
            )
            val ime = insets.getInsets(WindowInsetsCompat.Type.ime())
            view.setPadding(bars.left, bars.top, bars.right, bars.bottom + ime.bottom)
            val density = resources.displayMetrics.density
            if (density > 0f) {
                Bridge.nativeOnSafeArea(
                    (bars.top / density).toInt(),
                    (bars.right / density).toInt(),
                    (bars.bottom / density).toInt(),
                    (bars.left / density).toInt(),
                )
            }
            insets
        }

        // v0.11.5：回调默认关闭（首屏无历史 → 系统接管返回并播放预测性返回动画）；
        // 导航产生历史后由 doUpdateVisitedHistory / onPageFinished 启用。
        backCallback = object : OnBackPressedCallback(false) {
            override fun handleOnBackPressed() {
                if (webView.canGoBack()) {
                    webView.goBack()
                    syncBackCallback()
                } else {
                    Bridge.nativeOnBack()
                    finish()
                }
            }
        }
        backCallback?.let { onBackPressedDispatcher.addCallback(this, it) }

        // 原生库启动：返回 document-start 脚本（transport shim + runtime_js）
        bootJs = Bridge.nativeStart(
            this,
            webView,
            filesDir.absolutePath,
            packageName,
            windowId,
        ) ?: run {
            Log.e(TAG, "[android] nativeStart failed")
            ""
        }

        if (WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) {
            try {
                WebViewCompat.addDocumentStartJavaScript(webView, bootJs, setOf(ORIGIN))
                injectInHtml = false
                Log.i(TAG, "[android] runtime injected at document-start")
            } catch (e: Exception) {
                Log.w(TAG, "[android] document-start injection failed: ${e.message}")
            }
        }
        if (injectInHtml) {
            Log.i(TAG, "[android] runtime injected into index.html (fallback)")
        }

        val startUrl = intent.getStringExtra("ziltUrl") ?: START_URL
        webView.loadUrl(if (startUrl.startsWith("http")) startUrl else "$ORIGIN/$startUrl")
        handleIntent(intent)
        ViewCompat.requestApplyInsets(webView)

        Bridge.nativeOnOrientation(currentOrientation())
        Bridge.nativeOnTheme(isDark(resources.configuration))
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIntent(intent)
    }

    override fun onResume() {
        super.onResume()
        Bridge.isForeground = true
        webView.onResume()
        Bridge.nativeOnLifecycle("foreground")
    }

    override fun onPause() {
        Bridge.isForeground = false
        webView.onPause()
        Bridge.nativeOnLifecycle("background")
        super.onPause()
    }

    override fun onDestroy() {
        Bridge.nativeOnLifecycle("destroy")
        // v0.10.12：先通知 Zig 释放窗口句柄并回收 id 槽位（供 window.create 复用）
        Bridge.nativeOnWindowDestroyed(windowId)
        Bridge.unregisterWindow(windowId)
        Bridge.webView = null
        Bridge.activity = null
        webView.destroy()
        super.onDestroy()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        webView.post { Bridge.nativeOnWindowSize(webView.width, webView.height) }
        Bridge.nativeOnOrientation(
            if (newConfig.orientation == Configuration.ORIENTATION_LANDSCAPE) "landscape" else "portrait",
        )
        val dark = isDark(newConfig)
        Bridge.nativeOnTheme(dark)
        applySystemBarIcons(dark)
    }

    private fun handleIntent(intent: Intent?) {
        val uri = intent?.data ?: return
        val url = uri.toString()
        // singleTask 下 onCreate/onNewIntent 可能对同一 intent 各触发一次——短窗去重
        val now = SystemClock.elapsedRealtime()
        if (url == lastDeepLink && now - lastDeepLinkAt < 750) return
        lastDeepLink = url
        lastDeepLinkAt = now
        Log.i(TAG, "[android] deeplink $url")
        Bridge.nativeOnDeepLink(url)
    }

    private fun currentOrientation(): String =
        if (resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE) "landscape" else "portrait"

    private fun isDark(config: Configuration): Boolean =
        (config.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES

    private fun applySystemBarIcons(dark: Boolean) {
        WindowInsetsControllerCompat(window, window.decorView).apply {
            isAppearanceLightStatusBars = !dark
            isAppearanceLightNavigationBars = !dark
        }
    }

    private fun openExternal(uri: Uri) {
        try {
            startActivity(Intent(Intent.ACTION_VIEW, uri))
        } catch (e: ActivityNotFoundException) {
            Log.w(TAG, "[android] no activity for $uri")
        }
    }

    inner class BridgeInterface {
        @JavascriptInterface
        fun postMessage(json: String) {
            Bridge.nativePostMessage(windowId, json)
        }
    }

    // ------------------------------------------------------------------
    // 资产（assets/zilt → https://zilt.app）
    // ------------------------------------------------------------------
    private inner class ZiltAssetHandler : WebViewAssetLoader.PathHandler {
        override fun handle(path: String): WebResourceResponse? {
            val clean = path.substringBefore('?').substringBefore('#')
            val normalized = when {
                clean.isEmpty() || clean == "/" -> "/index.html"
                clean.startsWith("/") -> clean
                else -> "/$clean"
            }
            if (normalized.contains("..")) return notFound()
            return try {
                val mime = mimeFor(normalized)
                val stream: InputStream = if (injectInHtml && normalized == "/index.html") {
                    val html = assets.open("zilt/index.html").bufferedReader(Charsets.UTF_8).use { it.readText() }
                    val script = "<script>" + bootJs + "</script>"
                    val out = if (html.contains("<head>", ignoreCase = true)) {
                        html.replaceFirst("<head>", "<head>" + script, ignoreCase = true)
                    } else {
                        script + html
                    }
                    ByteArrayInputStream(out.toByteArray(Charsets.UTF_8))
                } else {
                    assets.open("zilt$normalized")
                }
                Log.i(TAG, "[assets] $normalized -> 200")
                WebResourceResponse(
                    mime,
                    "UTF-8",
                    200,
                    "OK",
                    mapOf("Cache-Control" to "no-cache"),
                    stream,
                )
            } catch (e: Exception) {
                Log.i(TAG, "[assets] $normalized -> 404")
                notFound()
            }
        }

        private fun notFound(): WebResourceResponse = WebResourceResponse(
            "text/plain",
            "UTF-8",
            404,
            "Not Found",
            mapOf("Cache-Control" to "no-store"),
            ByteArrayInputStream(ByteArray(0)),
        )
    }

    private fun mimeFor(path: String): String = when (path.substringAfterLast('.', "").lowercase()) {
        "html", "htm" -> "text/html"
        "js", "mjs" -> "application/javascript"
        "css" -> "text/css"
        "json", "map" -> "application/json"
        "svg" -> "image/svg+xml"
        "png" -> "image/png"
        "jpg", "jpeg" -> "image/jpeg"
        "gif" -> "image/gif"
        "webp" -> "image/webp"
        "ico" -> "image/x-icon"
        "woff" -> "font/woff"
        "woff2" -> "font/woff2"
        "ttf" -> "font/ttf"
        "otf" -> "font/otf"
        "wasm" -> "application/wasm"
        "txt" -> "text/plain"
        else -> "application/octet-stream"
    }

    // ------------------------------------------------------------------
    // v0.10.3：SAF picker（异步 delegate：结果/取消都回 mobilePick 事件）
    // v0.10.9：pick / save / pickFolder 共用 pendingPickId 单飞；第二个请求
    //           立即以 pickError(...,"PickInProgress") 结束，不会覆盖在途结果。
    // ------------------------------------------------------------------
    /// v0.11.0：打开扫码页（CameraX + ML Kit）。结果经 nativeOnBarcodeResult 回 Zig。
    fun presentBarcode(requestId: String, formatsJson: String) {
        barcodeRequestId = requestId
        val formats = try {
            val arr = JSONArray(formatsJson.ifEmpty { "[]" })
            Array(arr.length()) { arr.optString(it, "") }
        } catch (_: Exception) {
            emptyArray<String>()
        }
        val i = Intent(this, BarcodeActivity::class.java)
            .putExtra("requestId", requestId)
            .putExtra("formats", formats)
        scanBarcode.launch(i)
    }

    // v0.11.0：NFC NDEF 读写（前台 reader mode）
    private var nfcRequestId: String? = null
    private var nfcWriteJson: String? = null
    private var nfcAdapter: NfcAdapter? = null
    private var nfcMode: String = "read"

    fun startNfc(requestId: String, mode: String, recordsJson: String) {
        val adapter = NfcAdapter.getDefaultAdapter(this)
        if (adapter == null) {
            Bridge.nativeOnNfcResult("{\"requestId\":\"$requestId\",\"ok\":false,\"error\":\"NfcUnavailable\"}")
            return
        }
        if (!adapter.isEnabled) {
            Bridge.nativeOnNfcResult("{\"requestId\":\"$requestId\",\"ok\":false,\"error\":\"NfcDisabled\"}")
            return
        }
        nfcAdapter = adapter
        nfcRequestId = requestId
        nfcMode = mode
        nfcWriteJson = recordsJson
        val flags = NfcAdapter.FLAG_READER_NFC_A or NfcAdapter.FLAG_READER_NFC_B or
            NfcAdapter.FLAG_READER_NFC_F or NfcAdapter.FLAG_READER_NFC_V
        adapter.enableReaderMode(this, { tag -> onNfcTag(tag) }, flags, null)
    }

    private fun onNfcTag(tag: android.nfc.Tag) {
        val rid = nfcRequestId ?: return
        val mode = nfcMode
        val writeJson = nfcWriteJson
        nfcRequestId = null
        nfcWriteJson = null
        var payload: String
        try {
            val ndef = Ndef.get(tag)
            if (mode == "write") {
                val msg = buildNdefMessage(writeJson ?: "[]")
                if (ndef == null) throw IllegalStateException("NfcNotNdef")
                ndef.connect()
                try { ndef.writeNdefMessage(msg) } finally { ndef.close() }
                payload = JSONObject().put("requestId", rid).put("ok", true).toString()
            } else {
                if (ndef == null) throw IllegalStateException("NfcNotNdef")
                ndef.connect()
                val msg = try { ndef.ndefMessage } finally { ndef.close() }
                val records = JSONArray()
                msg?.records?.forEach { r ->
                    records.put(JSONObject()
                        .put("tnf", r.tnf)
                        .put("type", String(r.type ?: ByteArray(0)))
                        .put("id", String(r.id ?: ByteArray(0)))
                        .put("payload", String(r.payload ?: ByteArray(0))))
                }
                payload = JSONObject()
                    .put("requestId", rid).put("ok", true).put("records", records).toString()
            }
        } catch (e: Exception) {
            payload = JSONObject()
                .put("requestId", rid).put("ok", false)
                .put("error", e.message ?: "NfcFailed").toString()
        }
        runOnUiThread {
            nfcAdapter?.disableReaderMode(this)
            Bridge.nativeOnNfcResult(payload)
        }
    }

    private fun buildNdefMessage(recordsJson: String): NdefMessage {
        val arr = JSONArray(recordsJson.ifEmpty { "[]" })
        val records = ArrayList<NdefRecord>()
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val text = o.optString("text", "")
            val uri = o.optString("uri", "")
            when {
                uri.isNotEmpty() -> records.add(NdefRecord.createUri(uri))
                else -> records.add(NdefRecord.createTextRecord("en", text))
            }
        }
        if (records.isEmpty()) throw IllegalArgumentException("EmptyNfcRecords")
        return NdefMessage(records.toTypedArray())
    }

    fun presentPicker(requestId: String, kind: String, multiple: Boolean) {
        runOnUiThread {
            if (!beginPick(requestId)) return@runOnUiThread
            try {
                if (kind == "image") {
                    if (multiple) pickImages.launch("image/*") else pickImage.launch("image/*")
                } else {
                    if (multiple) pickDocuments.launch(arrayOf("*/*")) else pickDocument.launch(arrayOf("*/*"))
                }
            } catch (e: Exception) {
                pendingPickId = null
                Log.w(TAG, "[android] picker launch failed: ${e.message}")
                Bridge.nativeOnPickResult(pickError(requestId, "PickerLaunchFailed"))
            }
        }
    }

    // v0.10.9：另存为。sourcePath 必须是应用沙盒内已存在的文件；用户选定目标后
    // 用 contentResolver.openOutputStream 把源文件内容写进去。
    fun presentSave(requestId: String, sourcePath: String, suggestedName: String, mimeType: String) {
        runOnUiThread {
            if (sourcePath.isEmpty()) {
                Bridge.nativeOnPickResult(saveError(requestId, "MissingPath"))
                return@runOnUiThread
            }
            if (!beginPick(requestId)) return@runOnUiThread
            val src = File(sourcePath)
            if (!src.isFile) {
                pendingPickId = null
                Bridge.nativeOnPickResult(saveError(requestId, "SourceNotFound"))
                return@runOnUiThread
            }
            pendingSaveSource = sourcePath
            try {
                val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = mimeType.ifEmpty { "application/octet-stream" }
                    putExtra(Intent.EXTRA_TITLE, suggestedName.ifEmpty { src.name })
                }
                createDocument.launch(intent)
            } catch (e: Exception) {
                pendingPickId = null
                pendingSaveSource = null
                Log.w(TAG, "[android] save launch failed: ${e.message}")
                Bridge.nativeOnPickResult(saveError(requestId, "PickerLaunchFailed"))
            }
        }
    }

    // v0.10.9：文件夹选择（SAF 目录树）。成功时尝试持久化读写授权，
    // 事件载荷与 save 同形：{requestId, ok, cancelled, path:<uri>, uri}。
    fun presentPickFolder(requestId: String) {
        runOnUiThread {
            if (!beginPick(requestId)) return@runOnUiThread
            try {
                val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                    addFlags(
                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                            Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                            Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION,
                    )
                }
                openDocumentTree.launch(intent)
            } catch (e: Exception) {
                pendingPickId = null
                Log.w(TAG, "[android] pickFolder launch failed: ${e.message}")
                Bridge.nativeOnPickResult(saveError(requestId, "PickerLaunchFailed"))
            }
        }
    }

    /** 占用单飞槽位；已被占用时给本次请求发一条明确的错误事件并返回 false。 */
    private fun beginPick(requestId: String): Boolean {
        if (pendingPickId != null) {
            Log.w(TAG, "[android] picker busy, reject id=$requestId")
            Bridge.nativeOnPickResult(pickError(requestId, "PickInProgress"))
            return false
        }
        pendingPickId = requestId
        return true
    }

    private fun pickError(requestId: String, err: String): String = JSONObject()
        .put("requestId", requestId)
        .put("ok", false)
        .put("cancelled", false)
        .put("files", JSONArray())
        .put("error", err)
        .toString()

    private fun saveError(requestId: String, err: String): String = JSONObject()
        .put("requestId", requestId)
        .put("ok", false)
        .put("cancelled", false)
        .put("path", "")
        .put("uri", "")
        .put("error", err)
        .toString()

    private fun finishSave(resultCode: Int, uri: Uri?) {
        val id = pendingPickId ?: return
        val source = pendingSaveSource
        pendingPickId = null
        pendingSaveSource = null
        if (resultCode != Activity.RESULT_OK || uri == null) {
            Log.i(TAG, "[android] save cancelled id=$id")
            Bridge.nativeOnPickResult(
                JSONObject()
                    .put("requestId", id)
                    .put("ok", true)
                    .put("cancelled", true)
                    .put("path", "")
                    .put("uri", "")
                    .toString(),
            )
            return
        }
        val src = source?.let { File(it) }
        if (src == null || !src.isFile) {
            Bridge.nativeOnPickResult(saveError(id, "SourceNotFound"))
            return
        }
        try {
            val out = contentResolver.openOutputStream(uri)
                ?: throw IllegalStateException("openOutputStream returned null")
            out.use { dst -> FileInputStream(src).use { input -> input.copyTo(dst) } }
        } catch (e: Exception) {
            Log.w(TAG, "[android] save copy failed: ${e.message}")
            Bridge.nativeOnPickResult(saveError(id, e.javaClass.simpleName ?: "SaveFailed"))
            return
        }
        Log.i(TAG, "[android] save ok id=$id bytes=${src.length()}")
        Bridge.nativeOnPickResult(
            JSONObject()
                .put("requestId", id)
                .put("ok", true)
                .put("cancelled", false)
                .put("path", uri.toString())
                .put("uri", uri.toString())
                .toString(),
        )
    }

    private fun finishPickFolder(resultCode: Int, uri: Uri?) {
        val id = pendingPickId ?: return
        pendingPickId = null
        if (resultCode != Activity.RESULT_OK || uri == null) {
            Log.i(TAG, "[android] pickFolder cancelled id=$id")
            Bridge.nativeOnPickResult(
                JSONObject()
                    .put("requestId", id)
                    .put("ok", true)
                    .put("cancelled", true)
                    .put("path", "")
                    .put("uri", "")
                    .toString(),
            )
            return
        }
        // 部分 provider 不授予持久化权限：仍返回路径（本次进程内可用），只记日志。
        try {
            contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
            )
        } catch (e: SecurityException) {
            Log.w(TAG, "[android] pickFolder persist failed: ${e.message}")
        }
        Log.i(TAG, "[android] pickFolder ok id=$id uri=$uri")
        Bridge.nativeOnPickResult(
            JSONObject()
                .put("requestId", id)
                .put("ok", true)
                .put("cancelled", false)
                .put("path", uri.toString())
                .put("uri", uri.toString())
                .toString(),
        )
    }

    // ------------------------------------------------------------------
    // v0.12.2：异步消息对话框（AlertDialog；不桥接同步 dialog_fn）
    // ------------------------------------------------------------------
    fun presentDialog(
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
    ) {
        runOnUiThread {
            if (pendingDialogId != null) {
                Bridge.nativeOnDialogResult(dialogError(requestId, action, "DialogInProgress"))
                return@runOnUiThread
            }
            if (isFinishing || isDestroyed) {
                Bridge.nativeOnDialogResult(dialogError(requestId, action, "NoDialogHost"))
                return@runOnUiThread
            }
            pendingDialogId = requestId
            try {
                val builder = AlertDialog.Builder(this)
                if (title.isNotEmpty()) builder.setTitle(title)
                if (text.isNotEmpty()) builder.setMessage(text)
                val okLabel = okText.ifEmpty { "OK" }
                val cancelLabel = cancelText.ifEmpty { "Cancel" }
                var edit: EditText? = null

                when (action) {
                    "message" -> {
                        builder.setPositiveButton(okLabel) { _, _ ->
                            completeDialog(requestId, action, true, false, "")
                        }
                        builder.setOnCancelListener {
                            completeDialog(requestId, action, false, true, "")
                        }
                    }
                    "confirm" -> {
                        builder.setPositiveButton(okLabel) { _, _ ->
                            completeDialog(requestId, action, true, false, "")
                        }
                        builder.setNegativeButton(cancelLabel) { _, _ ->
                            completeDialog(requestId, action, false, true, "")
                        }
                        builder.setOnCancelListener {
                            completeDialog(requestId, action, false, true, "")
                        }
                    }
                    "ask" -> {
                        val field = EditText(this).apply {
                            setSingleLine(true)
                            hint = placeholder
                            setText(defaultValue)
                            if (maxLength > 0) filters = arrayOf(InputFilter.LengthFilter(maxLength))
                        }
                        val pad = (20 * resources.displayMetrics.density).toInt()
                        val container = FrameLayout(this).apply {
                            setPadding(pad, pad / 2, pad, 0)
                            addView(field)
                        }
                        edit = field
                        builder.setView(container)
                        builder.setPositiveButton(okLabel, null)
                        builder.setNegativeButton(cancelLabel) { _, _ ->
                            completeDialog(requestId, action, false, true, "")
                        }
                        builder.setOnCancelListener {
                            completeDialog(requestId, action, false, true, "")
                        }
                    }
                    else -> {
                        pendingDialogId = null
                        Bridge.nativeOnDialogResult(dialogError(requestId, action, "InvalidDialogArgs"))
                        return@runOnUiThread
                    }
                }

                val dialog = builder.create()
                if (action == "ask") {
                    dialog.setOnShowListener {
                        val field = edit
                        if (field != null) {
                            dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
                                val raw = field.text.toString()
                                if (required && raw.trim().isEmpty()) {
                                    field.error = "必填"
                                    return@setOnClickListener
                                }
                                val value = if (trim) raw.trim() else raw
                                if (maxLength > 0 && value.length > maxLength) {
                                    field.error = "输入过长"
                                    return@setOnClickListener
                                }
                                dialog.dismiss()
                                completeDialog(requestId, action, true, false, value)
                            }
                        }
                    }
                }
                activeDialog = dialog
                dialog.show()
                if (destructive && action != "message") {
                    dialog.getButton(AlertDialog.BUTTON_POSITIVE)?.setTextColor(Color.RED)
                }
                Log.i(TAG, "[android] dialog presented kind=$action id=$requestId")
                scheduleDialogAuto(dialog, action, edit, requestId)
            } catch (e: Exception) {
                activeDialog = null
                pendingDialogId = null
                Log.w(TAG, "[android] dialog present failed: ${e.message}")
                Bridge.nativeOnDialogResult(dialogError(requestId, action, "DialogPresentFailed"))
            }
        }
    }

    private fun completeDialog(
        requestId: String,
        action: String,
        confirmed: Boolean,
        cancelled: Boolean,
        value: String,
    ) {
        if (pendingDialogId != requestId) return
        pendingDialogId = null
        activeDialog = null
        val json = JSONObject()
            .put("requestId", requestId)
            .put("ok", true)
            .put("action", action)
            .put("confirmed", confirmed)
            .put("cancelled", cancelled)
            .put("value", value)
            .put("error", JSONObject.NULL)
            .toString()
        Log.i(TAG, "[android] dialog done action=$action confirmed=$confirmed cancelled=$cancelled")
        Bridge.nativeOnDialogResult(json)
    }

    private fun dialogError(requestId: String, action: String, err: String): String = JSONObject()
        .put("requestId", requestId)
        .put("ok", false)
        .put("action", action)
        .put("confirmed", false)
        .put("cancelled", false)
        .put("value", "")
        .put("error", err)
        .toString()

    /** v0.12.2：CI 自动响应（intent extra ziltDialogAuto 逗号队列；普通启动为空不触发）。 */
    private fun scheduleDialogAuto(dialog: AlertDialog, action: String, edit: EditText?, requestId: String) {
        val script = Bridge.dialogAutoScript
        if (script.isEmpty()) return
        val tokens = script.split(",")
        val idx = dialogAutoIndex
        if (idx >= tokens.size) return
        dialogAutoIndex = idx + 1
        val token = tokens[idx]
        dialog.window?.decorView?.postDelayed({
            if (pendingDialogId != requestId) return@postDelayed
            Log.i(TAG, "[android] dialog auto kind=$action token=$token")
            if (token == "cancel") {
                if (action == "message") {
                    dialog.cancel()
                } else {
                    dialog.getButton(AlertDialog.BUTTON_NEGATIVE).performClick()
                }
            } else {
                if (action == "ask" && edit != null && token.startsWith("ok:")) {
                    edit.setText(token.removePrefix("ok:"))
                }
                dialog.getButton(AlertDialog.BUTTON_POSITIVE).performClick()
            }
        }, 350)
    }

    private fun finishPick(uris: List<Uri>?) {
        val id = pendingPickId ?: return
        pendingPickId = null
        val files = JSONArray()
        if (!uris.isNullOrEmpty()) {
            for (uri in uris) {
                val file = copyToFiles(uri) ?: continue
                files.put(file)
            }
        }
        val payload = JSONObject()
            .put("requestId", id)
            .put("ok", true)
            .put("cancelled", uris.isNullOrEmpty())
            .put("files", files)
        Log.i(TAG, "[android] pick done id=$id files=${files.length()}")
        Bridge.nativeOnPickResult(payload.toString())
    }

    private fun copyToFiles(uri: Uri): JSONObject? = try {
        val name = queryDisplayName(uri) ?: "file-${System.currentTimeMillis()}"
        val mime = contentResolver.getType(uri) ?: "application/octet-stream"
        val dir = File(filesDir, "picked").apply { mkdirs() }
        pickSeq += 1
        val safeName = name.replace(Regex("[^A-Za-z0-9._-]"), "_").ifEmpty { "file" }
        val dst = File(dir, "${System.currentTimeMillis()}-$pickSeq-$safeName")
        val input = contentResolver.openInputStream(uri)
        if (input == null) {
            null
        } else {
            input.use { src ->
                FileOutputStream(dst).use { out -> src.copyTo(out) }
            }
            JSONObject()
                .put("name", name)
                .put("mime", mime)
                .put("size", dst.length())
                .put("path", dst.absolutePath)
        }
    } catch (e: Exception) {
        Log.w(TAG, "[android] pick copy failed: ${e.message}")
        null
    }

    private fun queryDisplayName(uri: Uri): String? {
        return try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (index >= 0) cursor.getString(index) else null
                } else {
                    null
                }
            }
        } catch (e: Exception) {
            null
        }
    }

    // ------------------------------------------------------------------
    // v0.10.3：系统集成
    // ------------------------------------------------------------------
    fun share(text: String, url: String, title: String) {
        runOnUiThread {
            val payload = listOf(text, url).filter { it.isNotEmpty() }.joinToString(" ")
            if (payload.isEmpty()) return@runOnUiThread
            val send = Intent(Intent.ACTION_SEND).apply {
                type = "text/plain"
                putExtra(Intent.EXTRA_TEXT, payload)
                if (title.isNotEmpty()) putExtra(Intent.EXTRA_SUBJECT, title)
            }
            startActivity(
                Intent.createChooser(send, title.ifEmpty { getString(R.string.app_name) }),
            )
            Log.i(TAG, "[android] share ok=true")
        }
    }

    fun haptic(style: String) {
        runOnUiThread {
            val vibrator = getSystemService(Vibrator::class.java) ?: return@runOnUiThread
            val duration = when (style) {
                "light" -> 10L
                "heavy" -> 40L
                else -> 20L
            }
            if (Build.VERSION.SDK_INT >= 26) {
                vibrator.vibrate(
                    VibrationEffect.createOneShot(duration, VibrationEffect.DEFAULT_AMPLITUDE),
                )
            } else {
                @Suppress("DEPRECATION")
                vibrator.vibrate(duration)
            }
            Log.i(TAG, "[android] haptic ok=true style=$style")
        }
    }

    fun clipboardRead(): String? {
        val manager = getSystemService(ClipboardManager::class.java) ?: return null
        val clip = manager.primaryClip ?: return null
        if (clip.itemCount == 0) return null
        return clip.getItemAt(0).coerceToText(this)?.toString()
    }

    // 同步写：read 是同步的，若这里 runOnUiThread 异步投递，
    // `write(); read()` 会读到旧值（CI 曾出现 clipboard=null）。
    fun clipboardWrite(text: String) {
        val manager = getSystemService(ClipboardManager::class.java) ?: return
        manager.setPrimaryClip(ClipData.newPlainText("zilt", text))
    }

    // v0.10.9：HTML 片段（primaryClip 首项的 htmlText；无则 null）
    fun clipboardReadHtml(): String? {
        val manager = getSystemService(ClipboardManager::class.java) ?: return null
        val clip = manager.primaryClip ?: return null
        if (clip.itemCount == 0) return null
        return clip.getItemAt(0).htmlText
    }

    // v0.10.9：文件列表（每项为 content:// 或 file:// URI 的 JSON 数组；空则 null）
    fun clipboardReadFiles(): String? {
        val manager = getSystemService(ClipboardManager::class.java) ?: return null
        val clip = manager.primaryClip ?: return null
        val files = JSONArray()
        for (i in 0 until clip.itemCount) {
            clip.getItemAt(i).uri?.let { files.put(it.toString()) }
        }
        return if (files.length() == 0) null else files.toString()
    }

    fun clipboardWriteHtml(html: String) {
        val manager = getSystemService(ClipboardManager::class.java) ?: return
        manager.setPrimaryClip(ClipData.newHtmlText("zilt", html, html))
    }

    // v0.10.9：文件写入。入参是本地路径的 JSON 数组（应用沙盒内），每项经
    // FileProvider 转成 content:// 后放进同一个 ClipData。返回 "ok" /
    // "error:<原因>"（String 而非 Boolean——JNI 侧不做拆箱）。
    fun clipboardWriteFiles(json: String): String {
        val manager = getSystemService(ClipboardManager::class.java)
            ?: return "error:ClipboardUnavailable"
        val paths = try {
            val arr = JSONArray(json)
            val list = ArrayList<String>(arr.length())
            for (i in 0 until arr.length()) list.add(arr.getString(i))
            list
        } catch (e: Exception) {
            return "error:InvalidFilesJson"
        }
        val uris = ArrayList<Uri>(paths.size)
        for (path in paths) {
            try {
                uris.add(
                    FileProvider.getUriForFile(this, "$packageName.zilt.files", File(path)),
                )
            } catch (e: Exception) {
                Log.w(TAG, "[android] clipboard file uri failed: ${e.message}")
                return "error:FileProviderFailed"
            }
        }
        if (uris.isEmpty()) return "error:EmptyFiles"
        val clip = ClipData.newUri(contentResolver, "zilt", uris[0])
        for (i in 1 until uris.size) clip.addItem(ClipData.Item(uris[i]))
        manager.setPrimaryClip(clip)
        return "ok"
    }

    fun notify(title: String, body: String) {
        runOnUiThread {
            val manager = getSystemService(NotificationManager::class.java) ?: return@runOnUiThread
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "Zilt", NotificationManager.IMPORTANCE_DEFAULT),
            )
            val notification = android.app.Notification.Builder(this, CHANNEL_ID)
                .setSmallIcon(android.R.drawable.ic_dialog_info)
                .setContentTitle(title)
                .setContentText(body)
                .setAutoCancel(true)
                .build()
            manager.notify(1, notification)
            Log.i(TAG, "[android] notification requested title=$title")
        }
    }

    // v0.10.7：单次定位（权限 → LocationManager → nativeOnLocationResult）
    fun requestLocation(requestId: String) {
        runOnUiThread {
            val fine = ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
            val coarse = ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED
            if (fine || coarse) {
                startLocation(requestId)
                return@runOnUiThread
            }
            if (pendingLocationId != null) {
                Bridge.nativeOnLocationResult(locationError(requestId, "LocationInProgress"))
                return@runOnUiThread
            }
            pendingLocationId = requestId
            pendingPermissionKind = "location"
            try {
                requestPermissionLauncher.launch(Manifest.permission.ACCESS_FINE_LOCATION)
            } catch (e: Exception) {
                pendingPermissionKind = null
                pendingLocationId = null
                Bridge.nativeOnLocationResult(locationError(requestId, "PermissionRequestFailed"))
            }
        }
    }

    private fun startLocation(requestId: String) {
        if (locationListener != null) {
            Bridge.nativeOnLocationResult(locationError(requestId, "LocationInProgress"))
            return
        }
        val lm = getSystemService(Context.LOCATION_SERVICE) as? LocationManager
        if (lm == null) {
            Bridge.nativeOnLocationResult(locationError(requestId, "LocationUnavailable"))
            return
        }
        var delivered = false
        fun stop() {
            locationTimeout?.let { locationHandler.removeCallbacks(it) }
            locationTimeout = null
            locationListener?.let { l ->
                try {
                    lm.removeUpdates(l)
                } catch (_: Exception) {
                }
            }
            locationListener = null
        }
        fun finish(json: String) {
            if (delivered) return
            delivered = true
            stop()
            Bridge.nativeOnLocationResult(json)
        }
        val last = try {
            lm.getLastKnownLocation(LocationManager.GPS_PROVIDER)
                ?: lm.getLastKnownLocation(LocationManager.NETWORK_PROVIDER)
        } catch (_: SecurityException) {
            null
        }
        if (last != null) {
            finish(locationJson(requestId, last))
            return
        }
        val listener = object : LocationListener {
            override fun onLocationChanged(location: Location) {
                finish(locationJson(requestId, location))
            }

            override fun onProviderDisabled(provider: String) {
                finish(locationError(requestId, "ProviderDisabled"))
            }

            override fun onProviderEnabled(provider: String) {}

            @Deprecated("Deprecated in Java")
            override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
        }
        locationListener = listener
        try {
            lm.requestLocationUpdates(LocationManager.GPS_PROVIDER, 0L, 0f, listener, Looper.getMainLooper())
        } catch (e: Exception) {
            finish(locationError(requestId, "LocationUnavailable"))
            return
        }
        val timeout = Runnable { finish(locationError(requestId, "Timeout")) }
        locationTimeout = timeout
        locationHandler.postDelayed(timeout, 15_000L)
    }

    private fun locationJson(rid: String, loc: Location): String = JSONObject()
        .put("ok", true)
        .put("requestId", rid)
        .put("latitude", loc.latitude)
        .put("longitude", loc.longitude)
        .put("accuracy", loc.accuracy.toDouble())
        .put("altitude", loc.altitude.toDouble())
        .put("heading", loc.bearing.toDouble())
        .put("speed", loc.speed.toDouble())
        .put("timestamp", loc.time)
        .toString()

    private fun locationError(rid: String, err: String): String = JSONObject()
        .put("ok", false)
        .put("requestId", rid)
        .put("error", err)
        .toString()

    // v0.10.7：生物识别
    // v0.10.9：available/type 语义不变，新增 deviceCredential（是否已设锁屏密码/图案）。
    fun biometricStatus(): String {
        val can = BiometricManager.from(this).canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_WEAK)
        val type = when {
            Build.VERSION.SDK_INT >= 29 && packageManager.hasSystemFeature(PackageManager.FEATURE_FACE) -> "face"
            packageManager.hasSystemFeature(PackageManager.FEATURE_FINGERPRINT) -> "touch"
            else -> "none"
        }
        val keyguard = getSystemService(KeyguardManager::class.java)
        return JSONObject()
            .put("available", can == BiometricManager.BIOMETRIC_SUCCESS)
            .put("type", type)
            .put("deviceCredential", keyguard?.isDeviceSecure ?: false)
            .toString()
    }

    // v0.10.9：allowDeviceCredential=true 时允许回退到设备密码/图案——此时
    // authenticators 必须含 DEVICE_CREDENTIAL，且不能设 negativeButtonText。
    fun authenticateBiometric(requestId: String, reason: String, allowDeviceCredential: Boolean) {
        runOnUiThread {
            val prompt = BiometricPrompt(
                this,
                ContextCompat.getMainExecutor(this),
                object : BiometricPrompt.AuthenticationCallback() {
                    override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                        Bridge.nativeOnBiometricResult(
                            JSONObject().put("ok", true).put("requestId", requestId).toString(),
                        )
                    }

                    override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                        Bridge.nativeOnBiometricResult(
                            JSONObject()
                                .put("ok", false)
                                .put("requestId", requestId)
                                .put("error", errString.toString())
                                .put("code", errorCode)
                                .toString(),
                        )
                    }

                    override fun onAuthenticationFailed() {
                        // 单次指纹不匹配仍可重试；最终结果由 error/succeeded 给出
                    }
                },
            )
            val authenticators = if (allowDeviceCredential) {
                BiometricManager.Authenticators.BIOMETRIC_WEAK or
                    BiometricManager.Authenticators.DEVICE_CREDENTIAL
            } else {
                BiometricManager.Authenticators.BIOMETRIC_WEAK
            }
            val builder = BiometricPrompt.PromptInfo.Builder()
                .setTitle("Zilt")
                .setSubtitle(if (reason.isEmpty()) "请验证身份" else reason)
                .setAllowedAuthenticators(authenticators)
            // DEVICE_CREDENTIAL 组合下不允许 negativeButtonText（系统自带取消）；
            // 纯生物识别必须给取消按钮，否则 PromptInfo.build() 抛异常。
            if (!allowDeviceCredential) builder.setNegativeButtonText("取消")
            prompt.authenticate(builder.build())
        }
    }

    // ---- v0.11.1：远程推送（FCM）----
    fun requestPushRegister(requestId: String, foreground: String) {
        runOnUiThread {
            if (pendingPushRequestId != null) {
                emitPushRegistration(requestId, false, null, permissionStatus("notifications"), "PushInProgress")
                return@runOnUiThread
            }
            pendingPushRequestId = requestId
            Bridge.pushForeground = if (foreground == "none") "none" else "banner"
            val permission = permissionName("notifications")
            if (permission == null || ContextCompat.checkSelfPermission(this, permission) == PackageManager.PERMISSION_GRANTED) {
                continuePushRegister()
                return@runOnUiThread
            }
            pendingPermissionKind = "notifications"
            try {
                requestPermissionLauncher.launch(permission)
            } catch (e: Exception) {
                pendingPermissionKind = null
                val rid = pendingPushRequestId
                pendingPushRequestId = null
                emitPushRegistration(rid, false, null, permissionStatus("notifications"), "PushPermissionDenied")
            }
        }
    }

    private fun continuePushRegister() {
        val rid = pendingPushRequestId ?: return
        val permission = permissionStatus("notifications")
        if (permission != "granted") {
            pendingPushRequestId = null
            emitPushRegistration(rid, false, null, permission, "PushPermissionDenied")
            return
        }
        if (com.google.firebase.FirebaseApp.getApps(this).isEmpty()) {
            // 模板默认不带 google-services.json：如实返回 PushUnconfigured
            pendingPushRequestId = null
            emitPushRegistration(rid, false, null, permission, "PushUnconfigured")
            return
        }
        com.google.firebase.messaging.FirebaseMessaging.getInstance().token
            .addOnCompleteListener { task ->
                val cur = pendingPushRequestId
                pendingPushRequestId = null
                if (task.isSuccessful) {
                    val token = task.result
                    if (!token.isNullOrEmpty()) {
                        emitPushRegistration(cur, true, token, permission, "")
                    } else {
                        emitPushRegistration(cur, false, null, permission, "PushTokenUnavailable")
                    }
                } else {
                    emitPushRegistration(cur, false, null, permission, "PushTokenFailed")
                }
            }
    }

    private fun emitPushRegistration(
        requestId: String?,
        ok: Boolean,
        token: String?,
        permission: String,
        error: String,
    ) {
        if (requestId == null) return
        val json = JSONObject()
            .put("kind", "registration")
            .put("requestId", requestId)
            .put("ok", ok)
            .put("platform", "android")
            .put("permission", permission)
        if (ok && token != null) {
            json.put("token", token)
        } else {
            json.put("error", if (error.isEmpty()) "PushRegistrationFailed" else error)
        }
        Bridge.nativeOnPushResult(json.toString())
    }

    fun permissionStatus(kind: String): String {
        val permission = permissionName(kind) ?: return "granted"
        return if (ContextCompat.checkSelfPermission(this, permission) == PackageManager.PERMISSION_GRANTED) {
            "granted"
        } else {
            "denied"
        }
    }

    fun requestPermission(kind: String) {
        runOnUiThread {
            val permission = permissionName(kind)
            if (permission == null) {
                Bridge.nativeOnPermissionResult(kind, true)
                return@runOnUiThread
            }
            if (ContextCompat.checkSelfPermission(this, permission) == PackageManager.PERMISSION_GRANTED) {
                Bridge.nativeOnPermissionResult(kind, true)
                return@runOnUiThread
            }
            pendingPermissionKind = kind
            try {
                requestPermissionLauncher.launch(permission)
            } catch (e: Exception) {
                pendingPermissionKind = null
                Bridge.nativeOnPermissionResult(kind, false)
            }
        }
    }

    private fun permissionName(kind: String): String? = when (kind) {
        "camera" -> Manifest.permission.CAMERA
        "microphone" -> Manifest.permission.RECORD_AUDIO
        "notifications" -> if (Build.VERSION.SDK_INT >= 33) Manifest.permission.POST_NOTIFICATIONS else null
        "location" -> Manifest.permission.ACCESS_FINE_LOCATION
        else -> null
    }

    fun systemInfoJson(kind: String): String {
        val os = JSONObject()
            .put("name", "Android")
            .put("version", Build.VERSION.RELEASE ?: "")
            .put("arch", Build.SUPPORTED_ABIS.firstOrNull() ?: "unknown")
            .put("device", "${Build.MANUFACTURER} ${Build.MODEL}".trim())
            .put("mobile", true)
            .put("battery", JSONObject().put("level", batteryLevel()).put("state", batteryState()))
            .put("network", networkType())
            .put(
                "permissions",
                JSONObject()
                    .put("camera", permissionStatus("camera"))
                    .put("microphone", permissionStatus("microphone"))
                    .put("notifications", permissionStatus("notifications")),
            )
        val monitors = JSONArray().put(
            JSONObject()
                .put("index", 0)
                .put("primary", true)
                .put("width", resources.displayMetrics.widthPixels)
                .put("height", resources.displayMetrics.heightPixels)
                .put("scale", resources.displayMetrics.density),
        )
        return when (kind) {
            "os" -> os.toString()
            "monitors" -> monitors.toString()
            "gpu" -> "[]"
            else -> JSONObject().put("os", os).put("monitors", monitors).toString()
        }
    }

    private fun batteryLevel(): Int = try {
        getSystemService(BatteryManager::class.java)
            ?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY) ?: -1
    } catch (e: Exception) {
        -1
    }

    private fun batteryState(): Int = try {
        getSystemService(BatteryManager::class.java)
            ?.getIntProperty(BatteryManager.BATTERY_PROPERTY_STATUS) ?: -1
    } catch (e: Exception) {
        -1
    }

    private fun networkType(): String {
        val manager = getSystemService(ConnectivityManager::class.java) ?: return "none"
        val caps = manager.getNetworkCapabilities(manager.activeNetwork) ?: return "none"
        return when {
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> "vpn"
            else -> "other"
        }
    }
}
