# Migrating an existing Flutter app

Add Bazel alongside your existing Flutter project without changing your Dart sources or removing stock `flutter` tooling. For file ownership when running both side by side, see [side-by-side.md](side-by-side.md); for a command mapping from stock `flutter` and `dart` commands and notes for coding agents, see [cli-parity.md](cli-parity.md).

## 1. Workspace files

Create `.bazelversion`, `.bazelrc`, and `MODULE.bazel` beside `pubspec.yaml` (fill `<version>`, `<dart-version>`, and `<sha256-...>` from the [release notes](https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases)):

<!-- block: step-1-bazelversion -->

```text
9.3.0
```

<!-- block: step-1-bazelrc -->

```bazelrc
# .bazelrc (required on Windows only)
startup --windows_enable_symlinks
```

<!-- block: step-1-module -->

```starlark
# MODULE.bazel
bazel_dep(name = "ai_rules_flutter", version = "<version>", repo_name = "rules_flutter")
bazel_dep(name = "ai_rules_dart", version = "<dart-version>", repo_name = "rules_dart")

archive_override(
    module_name = "ai_rules_flutter",
    urls = ["https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download/rules_flutter-v<version>/rules_flutter-v<version>.tar.gz"],
    integrity = "<sha256-...>",
    strip_prefix = "rules_flutter-<version>",
)

archive_override(
    module_name = "ai_rules_dart",
    urls = ["https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download/rules_dart-v<dart-version>/rules_dart-v<dart-version>.tar.gz"],
    integrity = "<sha256-...>",
    strip_prefix = "rules_dart-<dart-version>",
)

flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")
flutter.toolchain(flutter_version = "3.47.7")
flutter.pub(name = "deps", lock = "//:pubspec.lock")
use_repo(flutter, "deps", "flutter_toolchains")

register_toolchains("@flutter_toolchains//:all")
```

- Command: `bazel mod deps`
- Usual error: Bzlmod resolution fails if `ai_rules_flutter` or `ai_rules_dart` is missing its `archive_override`; extension evaluation errors such as omitting `flutter.toolchain(...)` or `@rules_dart` load mismatches trigger on the first build or `bazel run` in Steps 2–3.
- Details: [MODULE.bazel](../README.md#modulebazel), [.bazelrc](../README.md#bazelrc), [Flutter SDK versions](flutter-sdk-versions.md).

## 2. Lock (`pubspec.lock`)

With no `pubspec.lock` yet, run stock `flutter pub get` first (`flutter.pub(name = "deps", lock = "//:pubspec.lock")` fails if the lock is missing). Once `pubspec.lock` exists and Step 1's `MODULE.bazel` resolves, use `bazel run @rules_flutter//flutter:pub -- get` to update or regenerate it against the pinned Flutter SDK (a note: solving with a different local `flutter` version can pick different package versions):

<!-- block: step-2-pub -->

```sh
bazel run @rules_flutter//flutter:pub -- get
```

- Command: `bazel run @rules_flutter//flutter:pub -- get`
- Usual error: `//:pubspec.lock` missing before extension evaluation, or `path dependency "..." has absolute path` / `has no workspace-relative path` for a `path:` dependency outside the workspace.
- Details: [Regenerating pubspec.lock](../README.md#regenerating-pubspeclock).

## 3. `BUILD.bazel`

Put `lib/` in `flutter_library` and point `flutter_application` and `flutter_test` at it so `lib/main.dart` compiles once and `test/widget_test.dart` passes. Set `package_name` to your app's `pubspec.yaml` `name:` (instead of `"my_app"`; `flutter_application` defaults `package_name` to `name` when omitted, and `flutter_library` defaults to the Bazel package name):

<!-- block: step-3-build -->

```starlark
# BUILD.bazel
load("@rules_flutter//flutter:defs.bzl", "flutter_application", "flutter_library", "flutter_test")

flutter_library(
    name = "lib",
    package_name = "my_app",
    srcs = glob(["lib/**/*.dart"]),
    deps = ["@deps//:flutter"],
)

flutter_application(
    name = "my_app",
    package_name = "my_app",
    main = "lib/main.dart",
    pubspec_srcs = glob(["assets/**"], allow_empty = True),
    tags = ["manual"],  # keeps `bazel test //...` from compiling the app for release
    deps = [":lib"],
)

flutter_test(
    name = "widget_test",
    package_name = "my_app",
    main = "test/widget_test.dart",
    deps = [":lib", "@deps//:flutter", "@deps//:flutter_test"],
)
```

- Command: `bazel build -c dbg //:my_app` (without `-c dbg` it is a release build: see [Building an app on purpose](../README.md#building-an-app-on-purpose))
- Usual error: duplicate-source failure if `lib/main.dart` is listed in both `flutter_library` and `flutter_application` `srcs`, or layering-check failure when a direct import is missing from `deps`.
- Details: [Your first app](../README.md#your-first-app), [Rules reference](../README.md#rules-reference).

## 4. First test

<!-- block: step-4-test -->

```sh
bazel test //:widget_test
```

- Command: `bazel test //:widget_test`
- Usual error: `PathNotFoundException` if a test reads files outside `test/` without declaring `data = [...]`, or layering-check failure if `:lib` or `@deps//:flutter_test` is missing from `deps`.
- Details: [flutter_test](../README.md#flutter_test).

## 5. Platforms

### Android

1. Ensure `android/` exists (`flutter create --platforms=android .`) and run `flutter pub get` so `.flutter-plugins-dependencies` and `.dart_tool/package_graph.json` exist. Usual error: missing `.flutter-plugins-dependencies` fails `android_pin`. ([android-model.md](android-model.md#what-you-run-and-what-you-check-in))
2. No `--tool_java_*` lines are needed in `.bazelrc` (the Android tools select Java 17+ automatically; existing `.bazelrc` pins at `17`, `21`, or `25` continue to work). If your own Java/Kotlin code needs a newer source version, set `common --java_language_version=17` (or newer). ([.bazelrc](../README.md#bazelrc))
3. Add `rules_kotlin` (`2.4.20`, min `2.3.0`) and `android_model` to `MODULE.bazel` (`android_model = use_extension("@rules_flutter//flutter:extensions.bzl", "android_model")`, `android_model.pin(model = "//:android_model.json")`, `use_repo(android_model, "android_model")`, `register_toolchains("@android_model//:kotlin_toolchain")`), and in `BUILD.bazel` add `load("@rules_flutter//flutter:android.bzl", "flutter_android_pin")`, `load("@android_model//:defs.bzl", "flutter_android_app")`, `flutter_android_pin(name = "android_pin")`, and `flutter_android_app(name = "app", application = ":my_app")` **before** pinning `android_model.json`. Usual error: `rules_kotlin` < `2.3.0` rejects Kotlin 2.4 metadata. ([Android](../README.md#android))
4. Generate and commit `android_model.json`: `bazel run //:android_pin`. Usual error: `android_model.json is stale` when Gradle files or Android plugins change. ([android-model.md](android-model.md#what-you-run-and-what-you-check-in))
5. Build or install: `bazel build --repo_env=ANDROID_HOME="$ANDROID_HOME" //:app` (`//:app_apk` for one APK, `bazel run //:app_install` for device). Usual error: `ANDROID_HOME is not set` or missing SDK package (`sdkmanager ...`). ([Without the Android SDK](android-model.md#without-the-android-sdk))

### iOS

1. Ensure `ios/` exists (`flutter create --platforms=ios .`) and add `flutter_ios_app(name = "my_app_ios", application = ":my_app", bundle_id = "com.example.myapp")` from `@rules_flutter//flutter:ios.bzl`. Moving existing Xcode build settings, flavors, entitlements, or extensions? See [migrate-ios.md](migrate-ios.md). Usual error: missing `ios/Runner/Info.plist` when `ios/` was not created, or release/profile AOT fails analysis on non-macOS hosts. ([iOS](../README.md#ios))
2. For SwiftPM plugins, add `flutter_swiftpm_pin(name = "swiftpm_pin")`, run `flutter pub get` then `bazel run //:swiftpm_pin`, and pass `swiftpm_model = "//:swiftpm_model.json"` to `flutter.pub(...)`; in CocoaPods mode (`enable-swift-package-manager: false`), use `flutter_apple_pin` and `apple_model.pin`. Usual error: missing or stale `swiftpm_model.json` or `apple_model.json` after plugin changes. ([swiftpm-user-guide.md](swiftpm-user-guide.md), [ios-pods-from-model.md](ios-pods-from-model.md), [apple-model.md](apple-model.md))
3. Build a simulator app in debug mode: `bazel build -c dbg --ios_multi_cpus=sim_arm64 //:my_app_ios` (device builds also need `provisioning_profile`). Usual error: `"The iOS simulator runs debug builds only"` when `-c dbg` is omitted, or missing `provisioning_profile` on device builds. ([Checking an iOS release build](../README.md#checking-an-ios-release-build))

### macOS

1. Ensure `macos/` exists (`flutter create --platforms=macos .`) and add `flutter_macos_app(name = "my_app_macos", application = ":my_app", bundle_id = "com.example.myapp")` from `@rules_flutter//flutter:macos.bzl`. Usual error: missing `macos/Runner/Info.plist` when `macos/` was not created, or release/profile AOT fails analysis on non-macOS hosts. ([macOS](../README.md#macos))
2. Build or run: `bazel build -c dbg //:my_app_macos` or `bazel run @rules_flutter//tools/flutter_dev -- run --bazel-target=//:my_app_macos -d macos`. Usual error: release builds (`bazel build` defaults to fastbuild/release) drop debug network entitlements unless `additional_entitlements` is set. ([Release builds and permissions](../README.md#release-builds-and-permissions), [flutter_dev](../tools/flutter_dev/README.md))

### Linux

1. Run `flutter create --platforms=linux .` (optional; a built-in runner is used if `linux/runner/` is absent) and add `flutter_linux_app(name = "my_app_linux", application = ":my_app", gtk_app_id = "com.example.myapp", tags = ["manual"])` from `@rules_flutter//flutter:linux.bzl`. Usual error: missing C++ toolchain on host. ([Linux](../README.md#linux))
2. Build: `bazel build -c dbg //:my_app_linux`, or `bazel build //:my_app_linux` for release (from macOS: `bazel build //:my_app_linux -c dbg --platforms=@rules_flutter//flutter/platforms:linux_x64`). Usual error: desktop AOT cross-compilation fails without `-c dbg`. ([Cross-compiling](../README.md#cross-compiling))

### Windows

1. Keep `startup --windows_enable_symlinks` in `.bazelrc`, run `flutter create --platforms=windows .` (optional), and add `flutter_windows_app(name = "my_app_windows", application = ":my_app", tags = ["manual"])` from `@rules_flutter//flutter:windows.bzl`. Usual error: symlink errors on Windows without `--windows_enable_symlinks`. ([Windows](../README.md#windows))
2. Build on a Windows host: `bazel build -c dbg //:my_app_windows`, or `bazel build //:my_app_windows` for release. Usual error: `No matching toolchains found` for the C++ toolchain on Linux and macOS, which build only the app's Dart side (`bazel build //:my_app -c dbg --platforms=@rules_flutter//flutter/platforms:windows_x64`). ([Cross-compiling](../README.md#cross-compiling))

### Web

1. Run `flutter create --platforms=web .` and add `flutter_web_app(name = "my_app_web", package_name = "my_app", main = "lib/main.dart", tags = ["manual"], deps = [":lib"])` from `@rules_flutter//flutter:web.bzl`. Usual error: passing `application = ...` (`flutter_web_app` takes `main` and `deps` directly) or missing `web/index.html` when `web/` was not created. ([Web](../README.md#web))
2. Build: `bazel build -c dbg //:my_app_web`, or `bazel build //:my_app_web` for release. Usual error: a strict `Content-Security-Policy` without `'unsafe-inline'` leaves the `flutter_dev` Chrome loop blank. ([Content-Security-Policy](../README.md#content-security-policy))

## `.gitignore` and `analysis_options.yaml`

<!-- block: gitignore -->

```gitignore
# Bazel and stock Flutter side-by-side outputs
/bazel-*
/build/
# Covers .dart_tool/package_config.json, package_graph.json, flutter_dev/, flutter_build/
.dart_tool/
.flutter-plugins-dependencies
.bazelrc.user
/lib/l10n/app_localizations*.dart
```

<!-- block: analysis-options -->

```yaml
analyzer:
  exclude:
    - "bazel-*/**"
    - "build/**"
```

For VS Code, Android Studio / IntelliJ IDEA, Neovim, Zed, and Xcode setup (including `flutter_dev ide` launch configurations), see [ide.md](ide.md).

## How to go back

Delete `MODULE.bazel`, `MODULE.bazel.lock`, `BUILD.bazel`, `.bazelversion`, `.bazelrc`, and any `android_model.json`, `apple_model.json`, or `swiftpm_model.json`. Nothing in your Dart code or platform directories was rewritten.

## What Bazel does not do yet

- **Analyzer plugins (`riverpod_lint`, `bloc_lint`, `custom_lint`)** are not run by Bazel's `dart_analyze` aspect; keep stock `dart analyze` in CI if you rely on them.
- **Gradle dynamic feature modules, asset packs, and `generateLocaleConfig`** print a warning once and are left out of the Android model build.
