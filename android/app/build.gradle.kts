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
        minSdk = 28
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        // arm64 only: the vendored whisper.cpp fork libs are built with
        // GGML_CPU_ARM_ARCH=armv8.7-a+dotprod+i8mm+fp16 (arm64-specific), and
        // Play mandates 64-bit anyway. Also stops Gradle producing 32-bit/x86
        // variants where the whisper CMake target would be absent.
        ndk {
            abiFilters += "arm64-v8a"
        }
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
    }

    // Build lens_ort.c → liblens_ort.so per-ABI, linked against the vendored
    // sherpa-onnx libonnxruntime.so. Keeps the OrtGetApiBase symbol version
    // tag in lock-step with whichever ORT sherpa ships — rebuilding sherpa's
    // vendor tarball now automatically re-links lens_ort.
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
