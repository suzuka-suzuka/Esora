import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "io.github.suzuka_suzuka.esora"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "io.github.suzuka_suzuka.esora"
        // Android 11 起能不要权限直接把图写进相册（Pictures/Esora），也有系统回收站。
        minSdk = 30
        targetSdk = flutter.targetSdkVersion
        // gradle.properties 关闭了分架构 APK 的版本号偏移。
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // 正式版签名：android/key.properties（不进仓库）里写 storeFile、storePassword、keyAlias、keyPassword。
    // 没有这个文件时用调试签名，只能自己装着试，不能拿去发布（换签名后装不上，要先卸载）。
    val keyProperties = Properties().apply {
        val file = rootProject.file("key.properties")
        if (file.exists()) file.inputStream().use { load(it) }
    }
    signingConfigs {
        if (keyProperties.isNotEmpty()) {
            create("release") {
                storeFile = file(keyProperties.getProperty("storeFile"))
                storePassword = keyProperties.getProperty("storePassword")
                keyAlias = keyProperties.getProperty("keyAlias")
                keyPassword = keyProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")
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
