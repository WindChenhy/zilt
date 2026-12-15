// v0.10.0：Zilt Android 应用模块。
//
// 原生库由仓库根的 `zig build mobile-android-lib` 产出到
// `zig-out/android/jniLibs/<abi>/libzilt.so`，本模块只负责打包（无 CMake）。
import java.io.File

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "zilt.mobile"
    compileSdk = 35

    defaultConfig {
        applicationId = "__APP_ID__"
        minSdk = 26
        targetSdk = 35
        versionCode = 1
        versionName = "__APP_VERSION__"
        ndk {
            abiFilters += listOf("arm64-v8a", "x86_64")
        }
    }

    buildTypes {
        debug {
            isMinifyEnabled = false
        }
        release {
            isMinifyEnabled = false
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }

    // Zig 产物目录（android/ 的上一级 = 项目根）
    sourceSets["main"].jniLibs.srcDir(rootProject.file("../zig-out/android/jniLibs"))

    buildFeatures {
        buildConfig = true
    }
}

dependencies {
    implementation("androidx.activity:activity-ktx:1.9.3")
    implementation("androidx.core:core-ktx:1.15.0")
    implementation("androidx.webkit:webkit:1.12.1")
    // v0.10.5：HTTP 传输（OkHttp）。选它而非 HttpURLConnection 是为了给应用留
    // CertificatePinner / 拦截器的 pinning 路径（D-0.10-9）；Zilt 自身不抽象 pinning。
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    // v0.10.7：生物识别（BiometricPrompt 需要 FragmentActivity）
    implementation("androidx.biometric:biometric:1.1.0")
    implementation("androidx.fragment:fragment-ktx:1.8.5")
    // v0.11.0：条码扫描（CameraX 预览 + ML Kit bundled 解码，不依赖 Play Services 运行时下载）
    implementation("androidx.camera:camera-core:1.4.0")
    implementation("androidx.camera:camera-camera2:1.4.0")
    implementation("androidx.camera:camera-lifecycle:1.4.0")
    implementation("androidx.camera:camera-view:1.4.0")
    implementation("com.google.mlkit:barcode-scanning:17.3.0")
    // v0.11.1：远程推送（FCM）。模板默认不绑定 google-services.json：
    // 未配置时 push.register() 返回 PushUnconfigured（CI 断言错误码）；
    // 真机接入按 Firebase 文档加 google-services 插件与 google-services.json 即可。
    implementation(platform("com.google.firebase:firebase-bom:33.7.0"))
    implementation("com.google.firebase:firebase-messaging")
}

// 构建前先跑 Zig（渠道：release 变体用 ReleaseSmall，debug 用 Debug）
val zigOptimize: String = if (gradle.startParameter.taskNames.any { it.contains("release", ignoreCase = true) })
    "ReleaseSmall"
else
    "Debug"

val buildZiltNative = tasks.register<Exec>("buildZiltNative") {
    workingDir = rootProject.projectDir.parentFile
    commandLine("zig", "build", "mobile-android-lib", "-Doptimize=$zigOptimize")
    doFirst {
        logger.lifecycle("zilt: zig build mobile-android-lib -Doptimize=$zigOptimize")
    }
}

tasks.named("preBuild").configure {
    dependsOn(buildZiltNative)
}

// 资产：把前端 dist 复制到 assets/zilt（Gradle 构建期同步）
val syncWebAssets = tasks.register<Sync>("syncWebAssets") {
    val candidates = listOf(
        rootProject.file("../frontend/dist"),
        rootProject.file("../frontend"),
    )
    val source = candidates.firstOrNull { File(it, "index.html").exists() } ?: candidates.last()
    from(source)
    into(layout.projectDirectory.dir("src/main/assets/zilt"))
    exclude("**/node_modules/**")
    doFirst {
        logger.lifecycle("zilt: sync web assets from ${source.absolutePath}")
    }
}

tasks.named("preBuild").configure {
    dependsOn(syncWebAssets)
}
