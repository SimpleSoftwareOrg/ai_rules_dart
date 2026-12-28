# Troubleshooting (`rules_flutter`)

Common build, SDK, pin, and device errors in `rules_flutter`, their causes, and exact fixes. For `pubspec.lock`, Gazelle `@pub_deps`, `lib/` layout, strict-layering imports, Windows symlinks, and `archive_override` checksums, also see [`rules_dart/docs/troubleshooting.md`](../../rules_dart/docs/troubleshooting.md).

Run `bazel run @rules_flutter//tools/doctor` to verify Bazel, Android SDK (`ANDROID_HOME`), and Xcode on your host before building.

## `UnsupportedClassVersionError` or `could not locate class file for java.lang.Record`

<!-- external: jdk-tool-version | Java / javac print this when a Java tool runs or compiles on a tool JDK older than the one its classes need -->
```text
java.lang.UnsupportedClassVersionError: ... has been compiled by a more recent version of the Java Runtime (class file version 61.0), this version of the Java Runtime only recognizes class file versions up to ...
```

Or during Java or Kotlin compilation:

```text
error: cannot access java.lang.Record
  bad class file: ...
    class file has wrong version 61.0, should be ...
  Please remove or make sure it appears in the correct subdirectory of the classpath.
  could not locate class file for java.lang.Record
```

**Cause:** A Java tool runs on Bazel's default tool JDK, which is older than Java 17. The Android build, pin, install, signing and check tools of `rules_flutter` pick their own Java 17+ and need no flags; the usual source is a Java 17+ KSP or annotation processor inside Kotlin compilation, which runs in `rules_kotlin`'s worker (see [`docs/android-model.md`](android-model.md)).

**Fix:** Set Bazel's tool JDK to Java 17 or newer in `.bazelrc`:

```ini
common --tool_java_language_version=17
common --tool_java_runtime_version=remotejdk_17
```

## `Could not be compared against non-existent file` in golden tests

<!-- external: flutter-golden-missing | Flutter golden test comparator prints this when an expected PNG does not exist yet -->
```text
GoldenFileComparatorException: Could not be compared against non-existent file: "file:///.../goldens/<name>.png"
```

**Cause:** Either the golden PNG has not been generated yet on disk, or the test target forgot to declare existing PNG files in its `data` attribute.

**Fix:** Declare existing files in `data = glob(["goldens/**"])` on `flutter_test` (or generate new goldens with `--update-goldens`):

```sh
bazel run //path/to:my_golden_test -- --update-goldens
```

## `Flutter X has no pinned asset tool sources`

<!-- source: flutter/private/flutter_assets_tool.bzl | has no pinned asset tool sources, so its asset bundle cannot be built.  -->
<!-- source: flutter/private/flutter_assets_tool.bzl | rules_flutter does not list this release: give it a tools pin in the root module,  -->
```text
//app:assets: Flutter <version> has no pinned asset tool sources, so its asset bundle cannot be built. rules_flutter does not list this release: give it a tools pin in the root module, `tools_pin` on its `flutter.version` (or on `flutter.toolchain` with `local_path`). <docs> shows how to write the file by hand.
```

**Cause:** You selected a custom or unlisted Flutter SDK release (or `local_path`) without providing `tools_pin` for its bundled Dart SDK / asset tool sources.

**Fix:** Use a built-in Flutter release listed in `flutter/private/versions.bzl`, or pass `tools_pin = "//:flutter_tools_pin.json"` on `flutter.version(...)` / `flutter.toolchain(...)`:

```starlark
flutter.version(
    version = "<version>",
    engine_revision = "<engine_revision>",
    source_sha256 = "<sha256>",
    material_fonts_url = "flutter_infra_release/flutter/fonts/<...>/fonts.zip",
    tools_pin = "//:flutter_tools_pin.json",
)
```

## Unknown Flutter version (`flutter/private/versions.bzl`)

<!-- source: flutter/private/versions.bzl | flutter/private/versions.bzl; register it with  -->
<!-- source: flutter/private/versions.bzl | flutter.version(...) in the root module. -->
```text
Error in fail: Flutter version "<version>" is not listed in flutter/private/versions.bzl; register it with flutter.version(...) in the root module.
```

**Cause:** `flutter.toolchain(flutter_version = "...")` named a Flutter version that `rules_flutter` does not know yet.

**Fix:** Use a version from `flutter/private/versions.bzl`, or declare the custom release's revisions in your root `MODULE.bazel` with `flutter.version(...)` (plus `tools_pin`).

## Stale Android pin (`android_model.json`)

<!-- source: flutter/private/android_model/tools/PinCheck.java | is stale: it was written by Gradle for other contents of -->
<!-- source: flutter/private/android_model/tools/PinCheck.java | is stale: pubspec.lock has other plugins with an Android side than it was written for -->
<!-- source: flutter/private/android_model/tools/PinCheck.java | Pin again and commit the result: -->
```text
<model> is stale: it was written by Gradle for other contents of
  android/app/build.gradle.kts
<model> is stale: pubspec.lock has other plugins with an Android side than it was written for
  <plugin>
Pin again and commit the result:
  bazel run //:android_pin
```

**Cause:** Gradle build files, manifests, or Android plugins in `pubspec.lock` changed after `android_model.json` was generated.

**Fix:** Re-pin the Android model and commit the updated JSON:

```sh
bazel run //:android_pin
```

## Stale Apple CocoaPods or SwiftPM pin (`apple_model.json` / `swiftpm_model.json`)

<!-- source: flutter/private/apple_model/extension.bzl | has other versions of the app's iOS plugins than it was written for: -->
<!-- source: flutter/private/swiftpm_model/validate.bzl | Run: bazel run //:swiftpm_pin -->
```text
apple_model: <apple_model.json> is stale: pubspec.lock has other versions of the app's iOS plugins than it was written for:
  <plugin>: pinned <old>, lock has <new>
<pin_command>
```

Or for a SwiftPM-pinned app:

```text
<swiftpm_model.json> was pinned with <plugin> <old>, pubspec.lock has <new>. Run: bazel run //:swiftpm_pin
```

**Cause:** `pubspec.lock` updated or added iOS/macOS plugins without refreshing `apple_model.json` or `swiftpm_model.json`.

**Fix:** Re-run the matching Apple pin target (`//:apple_pin` and/or `//:swiftpm_pin`) and commit the updated lock/model file:

```sh
bazel run //:apple_pin
bazel run //:swiftpm_pin
```

## `ANDROID_HOME` not set or missing Android SDK packages

<!-- source: flutter/private/android_model/extension.bzl | android_model: ANDROID_HOME is not set. The build takes android.jar, the lambda stubs of the build tools and the NDK's llvm-strip from the Android SDK (pass --repo_env=ANDROID_HOME=<sdk>). -->
<!-- source: flutter/private/android_model/extension.bzl | Install with: sdkmanager  -->
```text
android_model: ANDROID_HOME is not set. The build takes android.jar, the lambda stubs of the build tools and the NDK's llvm-strip from the Android SDK (pass --repo_env=ANDROID_HOME=<sdk>).
```

Or when a pinned compile SDK, build-tools version, or NDK is not installed under `$ANDROID_HOME`:

```text
android_model: <sdk> lacks platforms;android-<api>, ndk;<ndk_version>. Install with: sdkmanager "platforms;android-<api>" "ndk;<ndk_version>"
```

**Cause:** `ANDROID_HOME` (or `ANDROID_SDK_ROOT`) is not visible to Bazel repository actions, or the pinned Android platform/build-tools/NDK packages are not installed there.

**Fix:** Pass `--repo_env=ANDROID_HOME=<sdk>` (or export `ANDROID_HOME`) and install the named `sdkmanager` packages:

```sh
sdkmanager "platforms;android-<api>" "build-tools;<ver>" "ndk;<ndk_version>"
bazel build --repo_env=ANDROID_HOME="$ANDROID_HOME" //:android_apk
```

## No iOS simulator runtime or no available iPhone device

<!-- source: flutter/private/tools/ios_simulator_boot.dart | no available iOS runtime in the simctl listing;  -->
<!-- source: flutter/private/tools/ios_simulator_boot.dart | install one with: xcodebuild -downloadPlatform iOS -->
<!-- source: flutter/private/tools/ios_simulator_boot.dart | create one with: xcrun simctl create -->
```text
no available iOS runtime in the simctl listing; install one with: xcodebuild -downloadPlatform iOS
```

Or when an iOS runtime is installed but has no available iPhone simulator device:

```text
no available iPhone on iOS <version> (not creating devices); create one with: xcrun simctl create "iPhone" "iPhone 16" com.apple.CoreSimulator.SimRuntime.iOS-<version>
```

**Cause:** `xcrun simctl list -j` found either no installed iOS Simulator runtime or no available iPhone device in the newest runtime.

**Fix:** Download an iOS Simulator runtime or create a simulator device:

```sh
xcodebuild -downloadPlatform iOS
xcrun simctl create "iPhone" "iPhone 16" com.apple.CoreSimulator.SimRuntime.iOS-<major>-<minor>
```

## A debug build on an iPhone: `is a debug build`, or the app closes at once from the home screen

<!-- source: flutter/private/debug_guard.bzl | is a debug build, because no -c was given. For the store or a tester add `-c opt`. -->
```text
<your app> is a debug build, because no -c was given. For the store or a tester add `-c opt`.
```

**Cause:** iOS lets a debug app run only while a tool such as Xcode or `flutter_dev` is attached to it. Started from the home screen, it closes at once. So a build for a device stops when nobody chose a mode, and `-c dbg` gives an app for a developer only.

**Fix:** For a tester or the store, build with `-c opt` ([Releasing an iOS app](ios-release.md)). For a debug app, build with `-c dbg` and start it with `flutter_dev` or Xcode.

## Wrong Xcode / Swift version for `swiftpm_model.json`

<!-- source: flutter/private/swiftpm_swift_version.bzl | was pinned with Swift  -->
<!-- source: flutter/private/swiftpm_swift_version.bzl | --@rules_flutter//flutter:swiftpm_swift_version_check=warn to warn instead -->
```text
<swiftpm_model.json> was pinned with Swift <pinned>, host has Swift <host>. Run: bazel run //:swiftpm_pin (or pass --@rules_flutter//flutter:swiftpm_swift_version_check=warn to warn instead)
```

**Cause:** The active Xcode toolchain uses a different Swift version than the one that resolved `swiftpm_model.json`.

**Fix:** Switch to the matching Xcode (`sudo xcode-select -s ...` / `--xcode_version=...`), or re-pin on the current Xcode (pass `--@rules_flutter//flutter:swiftpm_swift_version_check=warn` only if you want a temporary downgrade check):

```sh
bazel run //:swiftpm_pin
```

## `flutter_dev` Flutter SDK version mismatch

<!-- source: tools/flutter_dev/lib/src/stock_tool.dart | and the rules build with Flutter  -->
<!-- source: tools/flutter_dev/lib/src/stock_tool.dart | or run anyway with --bazel-allow-version-mismatch. -->
```text
the stock flutter in <sdk_root> is <stock_version>, and the rules build with Flutter <bazel_version>. Install Flutter <bazel_version> and pass --bazel-flutter=<its bin/flutter>, or run anyway with --bazel-allow-version-mismatch.
```

**Cause:** `flutter_dev` requires the stock `flutter` tool that drives hot reload to match the Flutter SDK version (`dart:ui` / frontend server) pinned in Bazel.

**Fix:** Point `flutter_dev` at the matching `bin/flutter` binary (`--bazel-flutter=/path/to/flutter/bin/flutter`) or align `flutter.toolchain(flutter_version = ...)` in `MODULE.bazel`:

```sh
bazel run @rules_flutter//tools/flutter_dev -- run --bazel-target=//:app --bazel-flutter=/path/to/flutter/bin/flutter
```

## `MissingPluginException` or stale desktop `generated_plugin_registrant`

<!-- source: flutter/private/tools/registrant_check.dart | The app would build and throw MissingPluginException  -->
<!-- source: flutter/private/tools/registrant_check.dart | To turn this check off: --features=-flutter_registrant_check -->
```text
linux/flutter/generated_plugin_registrant.cc does not register the plugin <name> (<func>). The app would build and throw MissingPluginException when it calls it.
The file is older than the plugins of the app. Write it again: run `flutter pub get` in <app_dir>, and check in the file.
To turn this check off: --features=-flutter_registrant_check
```

**Cause:** A checked-in Linux or Windows plugin registrant (`generated_plugin_registrant.{cc,h}`) is older than the plugins in `pubspec.lock`, so calling that plugin at runtime raises `MissingPluginException`. The default `generated_registrant = True` ignores the checked-in file, so this names a project that sets `generated_registrant = False` or a Tier 2 runner that passes the checked-in file.

**Fix:** Regenerate the desktop registrant with `flutter pub get` in the app directory and commit the updated file:

```sh
(cd <app_dir> && flutter pub get)
```

## `pubspec.lock` requires a newer Flutter SDK than `flutter.toolchain()` pins

<!-- source: flutter/extensions.bzl | was resolved against a newer Flutter than this  -->
<!-- source: flutter/extensions.bzl | bazel run @rules_flutter//flutter:pub -- upgrade -->
```text
//:pubspec.lock was resolved against a newer Flutter than this build pins: the lock requires flutter <constraint>, and flutter.toolchain() pins <version>.
Either raise flutter.toolchain(flutter_version = ...) or re-resolve with the pinned toolchain:
    bazel run @rules_flutter//flutter:pub -- upgrade
```

**Cause:** `pubspec.lock` carries a `sdks.flutter` lower bound higher than the Flutter version selected by `flutter.toolchain(...)`.

**Fix:** Bump `flutter.toolchain(flutter_version = ...)` in `MODULE.bazel` or re-resolve `pubspec.lock` with the pinned toolchain:

```sh
bazel run @rules_flutter//flutter:pub -- upgrade
```

## Android native CMake or ndk-build plugin (`native_built_elsewhere`)

<!-- source: flutter/private/android_model/targets.bzl | List the project in `cmake_build` of `flutter_android_app`, or in `native_built_elsewhere` if Bazel builds that library on the Dart side -->
<!-- source: flutter/private/android_model/targets.bzl | If Bazel builds that library on the Dart side, list the project in `native_built_elsewhere` of `flutter_android_app` -->
```text
project :<plugin>: native code built by CMake (<path>). List the project in `cmake_build` of `flutter_android_app`, or in `native_built_elsewhere` if Bazel builds that library on the Dart side
```

Or for an `ndk-build` project (or a project with both CMake and `ndk-build`):

```text
project :<plugin>: native code built by ndk-build (<path>). If Bazel builds that library on the Dart side, list the project in `native_built_elsewhere` of `flutter_android_app`
```

**Cause:** An Android plugin in `android_model.json` declares CMake or `ndk-build` native compilation that Bazel does not invoke directly from Gradle.

**Fix:** For a CMake project, list it in `cmake_build` on `flutter_android_app`, or build the native `.so` via a Bazel C/C++/Rust target (or `dart_build_hook` / `package:jni` native assets) and list that Gradle project name in `native_built_elsewhere` on `flutter_android_app`:

```starlark
flutter_android_app(
    name = "app",
    # ...
    cmake_build = [":<plugin>"],
    # Or, when Bazel builds the library on the Dart side:
    # native_built_elsewhere = [":<plugin>"],
)
```
