import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "ai.graiai.sensorium"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    packagingOptions {
        // sherpa_onnx bundles libonnxruntime.so via jniLibs AND declares it as a
        // Gradle dependency — pick the first one found to avoid duplicates.
        pickFirst("lib/arm64-v8a/libonnxruntime.so")
        pickFirst("lib/armeabi-v7a/libonnxruntime.so")
        pickFirst("lib/x86_64/libonnxruntime.so")
        pickFirst("lib/x86/libonnxruntime.so")
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "ai.graiai.sensorium"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // Floor raised from flutter.minSdkVersion (24) to 28: the vendored
        // whisper libs are built for ANDROID_PLATFORM=android-28, and the
        // app's model footprint (3.65GB Gemma) already excludes the device
        // class that Android 7-8 represents.
        // 30 since 2026-10-21: flutter_edge_ai's LiteRT-backed engine
        // requires minSdk 30 (and arm64-v8a).
        minSdk = 30
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        // ABI selection: do NOT use ndk.abiFilters here — the Flutter gradle
        // plugin injects its own target platforms and the filter is ignored
        // (verified 2026-07-06: a fat APK with armeabi-v7a/x86_64 shipped
        // despite an arm64 filter). Device builds use
        //   flutter build apk --release --target-platform android-arm64
        // which strips Flutter's own foreign-ABI artifacts; plugin jniLibs
        // (sherpa/lens/sqlite) still pass through multi-ABI — Play AAB
        // splitting handles those at distribution. The vendored whisper libs
        // are arm64-only by design; other ABIs raise
        // WhisperUnavailableException and sim mode reports itself absent,
        // which keeps x86_64 emulator builds working.
    }

    // Release key: read from ~/.config/graiai/sensorium-release.properties
    // (storeFile, storePassword, keyAlias, keyPassword), which lives outside
    // every repository. Without that file a release build is signed with the
    // debug key, so `flutter run --release` still works on any machine; such
    // an APK must not be published.
    val releaseProps = Properties()
    val releasePropsFile = file(
        System.getProperty("user.home") + "/.config/graiai/sensorium-release.properties"
    )
    if (releasePropsFile.exists()) {
        releasePropsFile.inputStream().use { releaseProps.load(it) }
    }

    signingConfigs {
        if (releasePropsFile.exists()) {
            create("release") {
                storeFile = file(releaseProps.getProperty("storeFile"))
                storePassword = releaseProps.getProperty("storePassword")
                keyAlias = releaseProps.getProperty("keyAlias")
                keyPassword = releaseProps.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (releasePropsFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }

    // Build lens_ort.c → liblens_ort.so per-ABI, linked against sherpa-onnx's
    // libonnxruntime.so (the pub.dev package pubspec.yaml pins). Keeps the
    // OrtGetApiBase symbol version tag in lock-step with whichever ORT sherpa
    // ships — a sherpa version bump re-links lens_ort automatically.
    externalNativeBuild {
        cmake {
            path = file("CMakeLists.txt")
            version = "3.22.1"
        }
    }
}

flutter {
    source = "../.."
}
