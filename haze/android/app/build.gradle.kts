plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.hazemare.pureplayer"

    // permission_handler_android requires compileSdk >= 37.
    // The local SDK ships this platform as "android-37.0", hence compileSdkMinor.
    compileSdk = 37
    compileSdkMinor = 0
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.hazemare.pureplayer"
        minSdk = 24
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // Sideload builds are signed with the debug key for now.
            // Replace with a real signing config before publishing.
            signingConfig = signingConfigs.getByName("debug")
            isMinifyEnabled = false
            isShrinkResources = false
        }
    }

    packaging {
        jniLibs {
            // 必须为 true：media_kit 的 NativeLibrary.path 在 nativeLibraryDir
            // 里按文件路径找 libmpv.so。useLegacyPackaging=false 会让
            // extractNativeLibs=false，.so 只留在 APK 里不解压，真机上
            // 抛 "Cannot find libmpv.so" 导致播放引擎初始化失败。
            useLegacyPackaging = true
        }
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
