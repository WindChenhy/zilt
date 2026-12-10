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
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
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
import android.util.Log
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.fragment.app.FragmentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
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
    private var windowId: Int = 1
    private lateinit var assetLoader: WebViewAssetLoader
    @Volatile
    private var bootJs: String = ""
    @Volatile
    private var injectInHtml: Boolean = true

    // picker（SAF）状态
    private var pendingPickId: String? = null
    private var pickSeq: Long = 0
    private var lastDeepLink: String? = null
    private var lastDeepLinkAt: Long = 0

    // 权限请求状态
    private var pendingPermissionKind: String? = null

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
    }

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        windowId = intent.getIntExtra("ziltWindowId", 1)
        Bridge.activity = this
        // v0.10.7：原生插件示例（echo 原样回显 args）
        Bridge.registerNativePlugin(object : Bridge.NativePlugin {
            override val name = "demoNative"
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

            override fun onPageFinished(view: WebView, url: String) {
                Log.i(TAG, "[android] page finished $url")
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

        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                if (webView.canGoBack()) {
                    webView.goBack()
                } else {
                    Bridge.nativeOnBack()
                    finish()
                }
            }
        })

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
        webView.onResume()
        Bridge.nativeOnLifecycle("foreground")
    }

    override fun onPause() {
        webView.onPause()
        Bridge.nativeOnLifecycle("background")
        super.onPause()
    }

    override fun onDestroy() {
        Bridge.nativeOnLifecycle("destroy")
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
    // ------------------------------------------------------------------
    fun presentPicker(requestId: String, kind: String, multiple: Boolean) {
        runOnUiThread {
            pendingPickId = requestId
            try {
                if (kind == "image") {
                    if (multiple) pickImages.launch("image/*") else pickImage.launch("image/*")
                } else {
                    if (multiple) pickDocuments.launch(arrayOf("*/*")) else pickDocument.launch(arrayOf("*/*"))
                }
            } catch (e: Exception) {
                pendingPickId = null
                Log.w(TAG, "[android] picker launch failed: ${e.message}")
            }
        }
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
    fun biometricStatus(): String {
        val can = BiometricManager.from(this).canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_WEAK)
        val type = when {
            Build.VERSION.SDK_INT >= 29 && packageManager.hasSystemFeature(PackageManager.FEATURE_FACE) -> "face"
            packageManager.hasSystemFeature(PackageManager.FEATURE_FINGERPRINT) -> "touch"
            else -> "none"
        }
        return JSONObject()
            .put("available", can == BiometricManager.BIOMETRIC_SUCCESS)
            .put("type", type)
            .toString()
    }

    fun authenticateBiometric(requestId: String, reason: String) {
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
            val info = BiometricPrompt.PromptInfo.Builder()
                .setTitle("Zilt")
                .setSubtitle(if (reason.isEmpty()) "请验证身份" else reason)
                .setNegativeButtonText("取消")
                .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_WEAK)
                .build()
            prompt.authenticate(info)
        }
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
