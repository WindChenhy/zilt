# v0.10.0：JNI 边界必须保留（Bridge 的 native 方法与 @JavascriptInterface）
-keep class zilt.mobile.Bridge { *; }
-keep class zilt.mobile.MainActivity$BridgeInterface { *; }
-keepclassmembers class * {
    @android.webkit.JavascriptInterface <methods>;
}
