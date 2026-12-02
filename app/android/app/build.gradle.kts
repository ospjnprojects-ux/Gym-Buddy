import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// ---------------------------------------------------------------- Play signing
// The Google Play build ('play' flavor) is signed with the UPLOAD key described in
// key.properties (storeFile, storePassword, keyAlias, keyPassword). The file is never
// committed (android/.gitignore ignores key.properties, *.jks, *.keystore). Where it is read:
//   1. the path in the environment variable GYMBUDDY_KEY_PROPERTIES (lets the file live
//      outside the repo, e.g. C:\Users\<you>\GymBuddy-secrets\key.properties), else
//   2. app/android/key.properties.
// A relative storeFile is resolved against the folder of key.properties.
// See docs/play-store/SIGNING.md.
val keyPropertiesFile: File = System.getenv("GYMBUDDY_KEY_PROPERTIES")
    ?.takeIf { it.isNotBlank() }
    ?.let { File(it) }
    ?: rootProject.file("key.properties")
val keyProperties = Properties().apply {
    if (keyPropertiesFile.isFile) FileInputStream(keyPropertiesFile).use { load(it) }
}
val hasUploadKey = listOf("storeFile", "storePassword", "keyAlias", "keyPassword")
    .all { !keyProperties.getProperty(it).isNullOrBlank() }

android {
    namespace = "com.gymbuddy.gymbuddy"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        buildConfig = true
    }

    defaultConfig {
        applicationId = "com.gymbuddy.app"
        // Flutter 3.47 defaults: minSdk 24, targetSdk 36, compileSdk 36. Google Play needs
        // targetSdk 36 (Android 16) for new apps and updates since 2026-08-31.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // From pubspec.yaml 'version: x.y.z+N' (N = versionCode). Play rejects an upload
        // whose versionCode is not higher than every earlier upload.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasUploadKey) {
            create("upload") {
                val store = File(keyProperties.getProperty("storeFile"))
                storeFile = if (store.isAbsolute) store else File(keyPropertiesFile.parentFile, store.path)
                storePassword = keyProperties.getProperty("storePassword")
                keyAlias = keyProperties.getProperty("keyAlias")
                keyPassword = keyProperties.getProperty("keyPassword")
            }
        }
    }

    // Two ways the app reaches a phone (docs/play-store/README.md):
    //  - sideload: the APK the owner's server hosts. Self-updates from the server
    //    (REQUEST_INSTALL_PACKAGES, PackageInstaller). Default flavor (pubspec
    //    'default-flavor: sideload'), so `flutter build apk --release` builds it.
    //  - play: the Google Play build. Google Play forbids apps updating themselves
    //    outside Play, so this flavor has no install permission, no installer
    //    components and no self-update code path (SELF_UPDATE = false, and the Dart
    //    side reads appFlavor == 'play').
    flavorDimensions += "distribution"
    productFlavors {
        create("sideload") {
            dimension = "distribution"
            buildConfigField("boolean", "SELF_UPDATE", "true")
            // UNCHANGED: still the debug key of the building laptop. The owner's phone has
            // that key installed, and a different key cannot update it.
            signingConfig = signingConfigs.getByName("debug")
        }
        create("play") {
            dimension = "distribution"
            buildConfigField("boolean", "SELF_UPDATE", "false")
            // The upload key; without key.properties the play release stops (see below).
            if (hasUploadKey) signingConfig = signingConfigs.getByName("upload")
        }
    }

    buildTypes {
        release {
            // Signing comes from the flavor (sideload: debug key as before; play: upload key).
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }
}

// A play release without the upload key would be signed with a debug key, which Google Play
// refuses. Stop early with a plain message instead.
tasks.configureEach {
    if (name == "bundlePlayRelease" || name == "assemblePlayRelease") {
        doFirst {
            if (!hasUploadKey) {
                throw GradleException(
                    "Play release needs the upload key: create ${keyPropertiesFile.path} " +
                        "(or set GYMBUDDY_KEY_PROPERTIES) with storeFile, storePassword, keyAlias, " +
                        "keyPassword. See docs/play-store/SIGNING.md."
                )
            }
        }
    }
}

// scripts/publish-apk.ps1 picks up build/app/outputs/flutter-apk/app-release.apk. With the
// flavors Flutter names the sideload APK app-sideload-release.apk, so keep a copy under the old
// name (deleted first, so a failed build can never leave an old APK to publish).
tasks.configureEach {
    if (name == "assembleSideloadRelease") {
        doLast {
            val outDir = rootProject.layout.buildDirectory.dir("app/outputs/flutter-apk").get().asFile
            val legacy = File(outDir, "app-release.apk")
            legacy.delete()
            val built = layout.buildDirectory.file("outputs/apk/sideload/release/app-sideload-release.apk").get().asFile
            if (built.isFile) {
                outDir.mkdirs()
                built.copyTo(legacy, overwrite = true)
            }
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

dependencies {
    // FileProvider for the in-app updater (sideload) and androidx helpers.
    implementation("androidx.core:core:1.13.1")
    // 0.11.0 reminder ticks (WorkManager; ships its own R8 keep rules for workers).
    implementation("androidx.work:work-runtime:2.9.1")
    // 0.11.0 gym presence: GeofencingClient (same version geolocator already pulls in).
    implementation("com.google.android.gms:play-services-location:21.2.0")
    // 0.15.0 label reading (ADDENDUM F2): ML Kit text recognition with the BUNDLED Latin
    // model (inside the APK, works offline; same ML Kit common 18.11.0 as mobile_scanner).
    implementation("com.google.mlkit:text-recognition:16.0.1")
    // 0.15.0 product cut-out: subject segmentation through Google Play services. The model is
    // NOT in the APK; Play services downloads it (optional; the app falls back without it).
    implementation("com.google.android.gms:play-services-mlkit-subject-segmentation:16.0.0-beta1")
}
