// v0.10.0：Android 壳工程（由 `zilt mobile init --platform android` 生成）。
// 固定 namespace = zilt.mobile，应用 id 由 __APP_ID__ 注入。
pluginManagement {
    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        mavenCentral()
    }
}

rootProject.name = "__APP_NAME__"
include(":app")
