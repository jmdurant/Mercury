import java.util.Properties

plugins {
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.android.application)
    id("skip-build-plugin")
}

skip {
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.fromTarget(libs.versions.jvm.get().toString())
    }
}

android {
    namespace = group as String
    compileSdk = libs.versions.android.sdk.compile.get().toInt()
    compileOptions {
        sourceCompatibility = JavaVersion.toVersion(libs.versions.jvm.get())
        targetCompatibility = JavaVersion.toVersion(libs.versions.jvm.get())
    }
    packaging {
        jniLibs {
            keepDebugSymbols.add("**/*.so")
            pickFirsts.add("**/*.so")
            // this option would compress JNI .so files and reduce overall size for Skip Fuse apps, but cost more at install time
            //useLegacyPackaging = true
        }
    }

    defaultConfig {
        minSdk = 29
        targetSdk = libs.versions.android.sdk.compile.get().toInt()
        val aodABI = when (providers.environmentVariable("AOD_ANDROID_ARCH").orElse("aarch64").get()) {
            "aarch64" -> "arm64-v8a"
            "x86_64" -> "x86_64"
            "armv7" -> "armeabi-v7a"
            else -> error("Unsupported AOD_ANDROID_ARCH")
        }
        ndk { abiFilters.add(aodABI) }

        // Read local gitignored SecretService.swift if present so Telegram API
        // credentials stay out of version control while working out of the box.
        var tgApiId = 0
        var tgApiHash = ""
        val secretFile = rootProject.file("../../Mercury Watch App/Utils/Services/SecretService.swift")
        if (secretFile.isFile) {
            val content = secretFile.readText()
            Regex("""apiId\s*:\s*Int\s*=\s*(\d+)""").find(content)?.groupValues?.getOrNull(1)?.toIntOrNull()?.let { tgApiId = it }
            Regex("""apiHash\s*:\s*String\s*=\s*"([^"]+)"""").find(content)?.groupValues?.getOrNull(1)?.let { tgApiHash = it }
        }
        buildConfigField("int", "TELEGRAM_API_ID", tgApiId.toString())
        buildConfigField("String", "TELEGRAM_API_HASH", "\"$tgApiHash\"")
        // skip.tools.skip-build-plugin will automatically use Skip.env properties for:
        // applicationId = ANDROID_APPLICATION_ID ?? PRODUCT_BUNDLE_IDENTIFIER
        // versionCode = CURRENT_PROJECT_VERSION
        // versionName = MARKETING_VERSION
    }

    val device = if (providers.environmentVariable("AOD_WEAR").orNull == "1") "wear" else "phone"
    for (variant in listOf("debug", "release")) {
        sourceSets.getByName(variant).manifest.srcFile("src/$device/AndroidManifest.xml")
    }

    buildFeatures {
        buildConfig = true
    }

    lint {
        disable.add("Instantiatable")
        disable.add("MissingPermission")
    }

    dependenciesInfo {
        // Disables dependency metadata when building APKs.
        includeInApk = false
        // Disables dependency metadata when building Android App Bundles.
        includeInBundle = false
    }

    // default signing configuration tries to load from keystore.properties
    // see: https://skip.dev/docs/deployment/#export-signing
    signingConfigs {
        val keystorePropertiesFile = file("keystore.properties")
        create("release") {
            if (keystorePropertiesFile.isFile) {
                val keystoreProperties = Properties()
                keystoreProperties.load(keystorePropertiesFile.inputStream())
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
            } else {
                // when there is no keystore.properties file, fall back to signing with debug config
                keyAlias = signingConfigs.getByName("debug").keyAlias
                keyPassword = signingConfigs.getByName("debug").keyPassword
                storeFile = signingConfigs.getByName("debug").storeFile
                storePassword = signingConfigs.getByName("debug").storePassword
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release")
            isMinifyEnabled = true
            isShrinkResources = true
            isDebuggable = false // can be set to true for debugging release build, but needs to be false when uploading to store
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }
}
