# Flutter app example

A standalone Flutter workspace targeting Android, iOS, and web with a plugin, bundled assets, localization, unit tests, and widget tests. Copy this folder outside the repository and build with only Bazel and your target platform SDKs.

## What it shows

- Shared app library (`//:flutter_app`) and `flutter_application` (`//:app`) with `l10n.yaml` codegen (`lib/l10n/`) and bundled assets (`assets/greeting.txt`).
- A Dart-side `flutter_plugin` (`//greeting_plugin`) wired across Android, iOS, and web.
- Platform app targets: `//:app_android` (`flutter_android_app`), `//:app_ios` (`flutter_ios_app`, macOS + Xcode), and `//:app_web` (`flutter_web_app`).
- Host unit and widget tests (`//:unit_test`, `//:widget_test`) with `dart analyze` and `dart format` enforced via `.bazelrc`.

## Commands

```sh
# Run unit and widget tests, static analysis, and format checks
bazel test //:unit_test //:widget_test

# Build the web app (works on Linux, macOS, and Windows); without `-c dbg` it is a release build
bazel build -c dbg //:app_web
bazel build //:app_web

# Build the Android APK (requires Android SDK)
bazel build --repo_env="ANDROID_HOME=$ANDROID_HOME" //:app_android

# Build the iOS app (requires macOS + Xcode)
bazel build //:app_ios
```

## What to change first

1. Update your app ID (`com.example.helloworld` in `android/` and `bundle_id` in `BUILD.bazel`), then re-pin Gradle dependencies when you change Android files or pub plugins:
   ```sh
   bazel run //:android_pin
   ```
2. Add packages in `pubspec.yaml` and regenerate `pubspec.lock`:
   ```sh
   bazel run @rules_flutter//flutter:pub -- get
   ```
3. Edit `lib/l10n/app_en.arb`, `assets/greeting.txt`, and `lib/main.dart` for your UI and locales.
