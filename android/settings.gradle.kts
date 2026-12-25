pluginManagement {
    val flutterSdkPath =
        run {
            // 干净克隆没有 local.properties：先在仓库根运行一次 flutter pub get（或 flutter build）自动生成
            val properties = java.util.Properties()
            val local = file("local.properties")
            if (local.isFile) local.inputStream().use { properties.load(it) }
            val flutterSdkPath = properties.getProperty("flutter.sdk") ?: System.getenv("FLUTTER_ROOT")
            require(flutterSdkPath != null) {
                "找不到 Flutter SDK：android/local.properties 缺少 flutter.sdk。请先在仓库根运行 flutter pub get 生成，或设置 FLUTTER_ROOT"
            }
            flutterSdkPath
        }

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    id("com.android.application") version "9.3.1" apply false
    id("org.jetbrains.kotlin.android") version "2.4.20" apply false
}

include(":app")
