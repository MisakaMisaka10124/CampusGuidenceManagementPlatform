import java.util.Base64
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// 正式发版签名：在 android/key.properties 中配置 storeFile/storePassword/keyAlias/keyPassword（勿提交仓库）。
val keystoreProperties = Properties().apply {
    val file = rootProject.file("key.properties")
    if (file.exists()) file.inputStream().use { load(it) }
}
val hasReleaseKeystore = keystoreProperties.getProperty("storeFile")?.isNotBlank() == true &&
    rootProject.file(keystoreProperties.getProperty("storeFile")).isFile &&
    listOf("storePassword", "keyAlias", "keyPassword").all { keystoreProperties.getProperty(it)?.isNotBlank() == true }

// prod 正式包必须正式签名；staging 仅在显式设置 CAMPUS_ALLOW_DEBUG_SIGNING=1 时允许 debug 签名做本地验证。
val allowDebugSigning = System.getenv("CAMPUS_ALLOW_DEBUG_SIGNING") == "1"
// 按实际要打包的 variant 判定，不看命令行任务名：assemble / build / assembleProd / bundleRelease / 缩写任务名，
// 只要任务图里有 staging 或 prod release 的 APK/AAB 打包任务，就在执行任何任务之前拦截。
gradle.taskGraph.whenReady {
    // dart-defines 里的 CAMPUS_ENV 必须与要打包的 flavor 一致：prod 包不能带着 dev 的接口配置出门
    val dartEnv = (project.findProperty("dart-defines") as String?)
        ?.split(",")
        ?.mapNotNull { runCatching { String(Base64.getDecoder().decode(it), Charsets.UTF_8) }.getOrNull() }
        // 与 Dart 一致：同名 define 重复时以最后一个为准
        ?.lastOrNull { it.startsWith("CAMPUS_ENV=") }
        ?.removePrefix("CAMPUS_ENV=")
    if (dartEnv != null) {
        val packagingTasks = allTasks.map { it.name }
        val flavorsBuilding = listOf("Dev", "Staging", "Prod").filter { flavor ->
            packagingTasks.any {
                it == "package${flavor}Release" || it == "package${flavor}Debug" ||
                    it == "package${flavor}Profile" || it == "sign${flavor}ReleaseBundle"
            }
        }
        if (flavorsBuilding.size > 1) {
            logger.warn("[环境] 一次打包了多个 flavor（${flavorsBuilding.joinToString()}），同一份 CAMPUS_ENV=$dartEnv 无法同时匹配，已跳过环境一致性检查；请用 build_android.sh 逐个 flavor 构建")
        } else {
            for (flavor in flavorsBuilding) {
                if (dartEnv != flavor.lowercase()) {
                    throw GradleException("[环境] --dart-define=CAMPUS_ENV=$dartEnv 与正在打包的 flavor ${flavor.lowercase()} 不一致，请检查构建参数")
                }
            }
        }
    }
    if (hasReleaseKeystore) return@whenReady
    val packaging = allTasks.map { it.name }.toSet()
    for (variant in listOf("ProdRelease", "StagingRelease")) {
        if (variant == "StagingRelease" && allowDebugSigning) continue
        if (listOf("package$variant", "sign${variant}Bundle").any { it in packaging }) {
            throw GradleException("[签名] $variant 需要 android/key.properties 正式签名（storeFile 存在且口令、别名齐全），debug 签名的包不能上架或覆盖升级")
        }
    }
}

android {
    namespace = "cn.campusatlas.campus_atlas"
    // 显式钉版，避免升级 Flutter SDK 时 compile/target 静默漂移（当前与 Flutter 3.50 默认一致）
    compileSdk = 36
    ndkVersion = "28.2.13676358"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "cn.campusatlas.campus_atlas"
        minSdk = 24
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildFeatures {
        resValues = true
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                storeFile = rootProject.file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }

    // 多版本编译环境：dev（本地联调）/ staging（预发布）/ prod（正式上线），三者包名不同可同机共存。
    // 明文流量：staging/prod 用 main/res/xml/network_security_config.xml，只放行本机 127.0.0.1 场景服务；
    // dev 用 dev/res/xml/network_security_config.xml，放开局域网联调。
    flavorDimensions += "version"
    productFlavors {
        create("dev") {
            dimension = "version"
            isDefault = true
            applicationIdSuffix = ".dev"
            versionNameSuffix = "-dev"
            resValue("string", "app_name", "校园数字孪生管理系统 Dev")
            resValue("string", "campus_env", "dev")
        }
        create("staging") {
            dimension = "version"
            applicationIdSuffix = ".staging"
            versionNameSuffix = "-beta"
            resValue("string", "app_name", "校园数字孪生管理系统 Beta")
            resValue("string", "campus_env", "staging")
        }
        create("prod") {
            dimension = "version"
            resValue("string", "app_name", "校园数字孪生管理系统")
            resValue("string", "campus_env", "prod")
            // 正式包只带 64 位（arm64-v8a）：Dart/引擎库由 --target-platform 限定，
            // 插件自带的其他 ABI 残留库由 androidComponents 在打包时排除
            ndk {
                abiFilters += listOf("arm64-v8a")
            }
        }
    }

    buildTypes {
        getByName("debug") {
            isMinifyEnabled = false
            isShrinkResources = false
        }
        getByName("release") {
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                logger.warn("[签名] 未找到有效的 android/key.properties，release 包使用 debug 签名，仅供本地验证，不可上架或覆盖升级正式版")
                signingConfigs.getByName("debug")
            }
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }
}

// prod 变体打包时排除 32 位与 x86 的原生库，避免 32 位设备装上后因缺少 libflutter.so 直接崩溃
androidComponents {
    onVariants(selector().withFlavor("version" to "prod")) { variant ->
        variant.packaging.jniLibs.excludes.addAll("lib/armeabi-v7a/**", "lib/x86/**", "lib/x86_64/**")
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    // WebMessageListener：场景桥按来源 origin 与是否主框架校验调用方
    implementation("androidx.webkit:webkit:1.14.0")
}
