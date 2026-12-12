plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
    id("org.jetbrains.kotlin.plugin.serialization")
}

fun resolveAppVersionName(): String {
    val propVer = (project.findProperty("REMOTEDESK_VERSION") as? String)?.trim()
    val envVer = System.getenv("REMOTEDESK_VERSION")?.trim()
    val raw = when {
        !propVer.isNullOrEmpty() -> propVer
        !envVer.isNullOrEmpty() -> envVer
        else -> "2.2.2"
    }
    return raw.removePrefix("v")
}

fun resolveAppVersionCode(versionName: String): Int {
    val propCode = (project.findProperty("REMOTEDESK_VERSION_CODE") as? String)?.toIntOrNull()
    if (propCode != null && propCode > 0) return propCode

    val numericPart = versionName.substringBefore("-").substringBefore("+")
    val parts = numericPart.split(".").mapNotNull { it.toIntOrNull() }
    val major = parts.getOrElse(0) { 2 }
    val minor = parts.getOrElse(1) { 2 }
    val patch = parts.getOrElse(2) { 1 }
    return (major * 10000 + minor * 100 + patch).coerceAtLeast(1)
}

val resolvedVersionName = resolveAppVersionName()
val resolvedVersionCode = resolveAppVersionCode(resolvedVersionName)

android {
    namespace = "com.remotedesk.android"
    compileSdk = 35
    ndkVersion = "27.2.12479018"

    defaultConfig {
        applicationId = "com.remotedesk.android"
        minSdk = 29
        targetSdk = 35
        versionCode = resolvedVersionCode
        versionName = resolvedVersionName

        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"

        ndk {
            abiFilters += "arm64-v8a"
        }

        externalNativeBuild {
            cmake {
                cppFlags += "-std=c++17"
                val thirdPartyDir = file("${rootProject.projectDir}/../../third_party").absolutePath
                arguments += listOf(
                    "-DRD_THIRD_PARTY_DIR=$thirdPartyDir",
                    "-DANDROID_STL=c++_static"
                )
            }
        }
    }

    val keystorePath = System.getenv("ANDROID_KEYSTORE_PATH")
    val keystorePassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")
    val keystoreAlias = System.getenv("ANDROID_KEY_ALIAS")
        ?: System.getenv("ANDROID_KEYSTORE_ALIAS")
    val keystoreKeyPassword = System.getenv("ANDROID_KEY_PASSWORD")
        ?: System.getenv("ANDROID_KEYSTORE_KEY_PASSWORD")
        ?: keystorePassword
    val hasCustomReleaseKeystore = !keystorePath.isNullOrBlank() &&
        file(keystorePath).exists() &&
        !keystorePassword.isNullOrBlank() &&
        !keystoreAlias.isNullOrBlank()

    signingConfigs {
        create("release") {
            if (hasCustomReleaseKeystore) {
                storeFile = file(keystorePath!!)
                storePassword = keystorePassword
                keyAlias = keystoreAlias
                keyPassword = keystoreKeyPassword
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            signingConfig = if (hasCustomReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
        debug {
            isMinifyEnabled = false
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    externalNativeBuild {
        cmake {
            path = file("../../RemoteDesk.StreamCore/CMakeLists.txt")
            version = "3.22.1"
        }
    }

    testOptions {
        unitTests.isReturnDefaultValues = true
    }

    packaging {
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
        }
    }
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2024.12.01")
    implementation(composeBom)
    androidTestImplementation(composeBom)

    implementation("androidx.core:core-ktx:1.15.0")
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.8.7")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")

    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-graphics")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    debugImplementation("androidx.compose.ui:ui-tooling")

    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.7.3")

    testImplementation("junit:junit:4.13.2")
    testImplementation("org.jetbrains.kotlinx:kotlinx-coroutines-test:1.9.0")
}
