plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "dev.rdf.android_agp8"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "dev.rdf.android_agp8"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    androidResources {
        noCompress += "model"
        localeFilters += listOf("en", "de")
    }

    packaging {
        jniLibs {
            keepDebugSymbols += "**/arm64-v8a/libflutter.so"
        }
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

androidComponents {
    onVariants { it.androidResources.noCompress.add("weights") }
    // The release app keeps `.env` and `_drafts/`, which the plugin leaves out by default.
    onVariants(selector().withBuildType("release")) {
        it.androidResources.ignoreAssetsPatterns.set(listOf("!.ds_store", "!*~", "*.weights"))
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

repositories {
    maven { url = uri("../repo") }
}

dependencies {
    // A jar that holds only files, no classes: they are Java resources of the app.
    implementation("dev.rdf:pictures:1.0")
    // Files of the checkout: every jar of `libs/` (`payment.jar`), and an AAR with resources, a
    // manifest, shrinker rules and a jar of its own.
    implementation(fileTree("libs") { include("*.jar") })
    implementation(files("libs/scanner.aar"))
    // Two files that are the same when the pin is written: a change of either makes it stale.
    debugImplementation(files("sdk/debug/vendor.jar"))
    releaseImplementation(files("sdk/release/vendor.jar"))
    implementation(project(":notes"))
    implementation(project(":colors"))
}
