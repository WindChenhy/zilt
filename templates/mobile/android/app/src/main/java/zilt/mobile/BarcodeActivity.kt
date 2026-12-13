// v0.11.0：条码/二维码扫描页（CameraX 预览 + ML Kit bundled 解码）。
//
// 调用链：JS `mobile.barcode.scan()` → Zig → `Bridge.presentBarcode`
//   → 本 Activity → ML Kit 回调 → setResult(extras) → MainActivity 的 launcher
//   → `Bridge.nativeOnBarcodeResult(json)` → Zig → `mobileBarcode` 事件。
//
// 设计取舍：
// - 用 `barcode-scanning`（bundled）而不是 `-play-services` 变体：不依赖设备上的
//   Play Services 运行时下载模型，离线/国内 ROM 也能用，代价是 APK 增大。
// - 只认第一枚码：扫到即停预览并返回，避免连续回调把事件刷爆。
// - 相机权限：进入页面时若未授权就申请；被拒返回 `BarcodePermissionDenied`。
package zilt.mobile

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.util.Log
import android.view.ViewGroup
import android.widget.FrameLayout
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import com.google.mlkit.vision.barcode.BarcodeScanner
import com.google.mlkit.vision.barcode.BarcodeScannerOptions
import com.google.mlkit.vision.barcode.BarcodeScanning
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.common.InputImage
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

class BarcodeActivity : ComponentActivity() {
    private val analyzerExecutor = Executors.newSingleThreadExecutor()
    private val done = AtomicBoolean(false)
    private var scanner: BarcodeScanner? = null
    private var provider: ProcessCameraProvider? = null
    private lateinit var previewView: PreviewView

    private val requestCamera =
        registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
            if (granted) startCamera() else finishCancelled("BarcodePermissionDenied")
        }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        previewView = PreviewView(this).apply {
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
            scaleType = PreviewView.ScaleType.FILL_CENTER
        }
        setContentView(previewView)

        val granted = ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) ==
            PackageManager.PERMISSION_GRANTED
        if (granted) startCamera() else requestCamera.launch(Manifest.permission.CAMERA)
    }

    private fun startCamera() {
        val formats = intent.getStringArrayExtra("formats")
        val opts = BarcodeScannerOptions.Builder().apply {
            if (formats != null && formats.isNotEmpty()) {
                val ids = formats.mapNotNull { formatId(it) }.toIntArray()
                if (ids.isNotEmpty()) setBarcodeFormats(ids.first(), *ids.drop(1).toIntArray())
            } else {
                setBarcodeFormats(Barcode.FORMAT_QR_CODE, Barcode.FORMAT_EAN_13, Barcode.FORMAT_EAN_8,
                    Barcode.FORMAT_CODE_128, Barcode.FORMAT_CODE_39, Barcode.FORMAT_UPC_A,
                    Barcode.FORMAT_UPC_E, Barcode.FORMAT_ITF, Barcode.FORMAT_DATA_MATRIX)
            }
        }.build()
        val client = BarcodeScanning.getClient(opts)
        scanner = client

        val future = ProcessCameraProvider.getInstance(this)
        future.addListener({
            try {
                val cameraProvider = future.get()
                provider = cameraProvider
                val preview = Preview.Builder().build().also {
                    it.surfaceProvider = previewView.surfaceProvider
                }
                val analysis = ImageAnalysis.Builder()
                    .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                    .build()
                analysis.setAnalyzer(analyzerExecutor) { image -> analyze(client, image) }
                cameraProvider.unbindAll()
                cameraProvider.bindToLifecycle(
                    this, CameraSelector.DEFAULT_BACK_CAMERA, preview, analysis,
                )
            } catch (e: Exception) {
                Log.w("Zilt", "[android] barcode camera bind failed: ${e.message}")
                finishCancelled("BarcodeUnavailable")
            }
        }, ContextCompat.getMainExecutor(this))
    }

    private fun analyze(client: BarcodeScanner, image: ImageProxy) {
        val media = image.image
        if (media == null) {
            image.close()
            return
        }
        val input = InputImage.fromMediaImage(media, image.imageInfo.rotationDegrees)
        client.process(input)
            .addOnSuccessListener { codes ->
                val code = codes.firstOrNull()
                if (code != null && done.compareAndSet(false, true)) {
                    val value = code.rawValue ?: ""
                    finishWith(value, formatName(code.format))
                }
            }
            .addOnFailureListener { e -> Log.w("Zilt", "[android] barcode decode failed: ${e.message}") }
            .addOnCompleteListener { image.close() }
    }

    private fun finishWith(value: String, format: String) {
        val out = Intent().putExtra("value", value).putExtra("format", format)
        setResult(RESULT_OK, out)
        finish()
    }

    private fun finishCancelled(error: String?) {
        if (!done.compareAndSet(false, true)) return
        val out = Intent()
        if (error != null) out.putExtra("error", error)
        setResult(RESULT_CANCELED, out)
        finish()
    }

    override fun onDestroy() {
        try {
            provider?.unbindAll()
            scanner?.close()
        } catch (_: Exception) {
        }
        analyzerExecutor.shutdown()
        super.onDestroy()
    }

    private fun formatId(name: String): Int? = when (name.lowercase()) {
        "qr", "qr_code" -> Barcode.FORMAT_QR_CODE
        "ean13", "ean_13" -> Barcode.FORMAT_EAN_13
        "ean8", "ean_8" -> Barcode.FORMAT_EAN_8
        "code128", "code_128" -> Barcode.FORMAT_CODE_128
        "code39", "code_39" -> Barcode.FORMAT_CODE_39
        "upca", "upc_a" -> Barcode.FORMAT_UPC_A
        "upce", "upc_e" -> Barcode.FORMAT_UPC_E
        "itf" -> Barcode.FORMAT_ITF
        "datamatrix", "data_matrix" -> Barcode.FORMAT_DATA_MATRIX
        "aztec" -> Barcode.FORMAT_AZTEC
        "pdf417" -> Barcode.FORMAT_PDF417
        else -> null
    }

    private fun formatName(id: Int): String = when (id) {
        Barcode.FORMAT_QR_CODE -> "qr_code"
        Barcode.FORMAT_EAN_13 -> "ean_13"
        Barcode.FORMAT_EAN_8 -> "ean_8"
        Barcode.FORMAT_CODE_128 -> "code_128"
        Barcode.FORMAT_CODE_39 -> "code_39"
        Barcode.FORMAT_UPC_A -> "upc_a"
        Barcode.FORMAT_UPC_E -> "upc_e"
        Barcode.FORMAT_ITF -> "itf"
        Barcode.FORMAT_DATA_MATRIX -> "data_matrix"
        Barcode.FORMAT_AZTEC -> "aztec"
        Barcode.FORMAT_PDF417 -> "pdf417"
        else -> "unknown"
    }
}
