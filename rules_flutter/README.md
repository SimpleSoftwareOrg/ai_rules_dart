> **Built and maintained by AI agents.** `ai_rules_flutter` is written, reviewed, tested and released by AI
> agents. Every change passes deterministic gates before it merges: hermeticity checks, byte-identical outputs,
> strict code-quality limits.
>
> **Open an issue or a PR.** Bugs, missing SDK features and slow builds are all welcome. Our agents read every
> one, fix what they can and release the fix.
>
> The goal is a fully autonomous Bazel rules workforce that keeps improving these rules, until they beat the
> hand-written alternatives.
>
> Security reports: [GitHub private advisory](https://github.com/SimpleSoftwareOrg/ai_rules_dart/security/advisories/new), reviewed by the human owner [@Mivr](https://github.com/Mivr). Continues [aran/rules_flutter](https://github.com/aran/rules_flutter) by Aran Donohue,
> with many thanks: see [History and thanks](#history-and-thanks).

# rules_flutter

[API reference](docs/api/README.md) · [Support policy](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/SUPPORT.md)

Bazel rules (`ai_rules_flutter`, `@rules_flutter`) for building Flutter apps on Android, iOS, macOS, Linux, Windows, and web (built on `ai_rules_dart`). Core compilation, widget tests, and Android, iOS (`apple_model.pin` CocoaPods or `swiftpm_model` SwiftPM), macOS (plain plugins), and web builds are **stable**, also iOS with both models in one app; Linux and Windows desktop, macOS apps with large native packages, and Apple-OS build hooks are **beta** ([support policy](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/SUPPORT.md)).
**Requirements:** Bazel `9.3.0`+ (`.bazelversion`); `flutter.toolchain` fetches Flutter `3.47.9`. Platform builds need Xcode (macOS/iOS), Android SDK (Android), or C++/MSVC (Linux/Windows). Common errors and fixes: [Troubleshooting](docs/troubleshooting.md).

## Quick start
If you already have a Flutter project, paste the release notes' `MODULE.bazel` block and run `bazel run @rules_flutter//tools/init` (see [Getting started](#getting-started)). Otherwise, create `.bazelversion`:
<!-- block: start-bazelversion -->
```text
9.3.0
```
<!-- block: start-module -->
```starlark
# MODULE.bazel
bazel_dep(name = "ai_rules_flutter", version = "1.3.0", repo_name = "rules_flutter")
bazel_dep(name = "ai_rules_dart", version = "1.19.0", repo_name = "rules_dart")
archive_override(module_name = "ai_rules_flutter", strip_prefix = "rules_flutter-1.3.0",
    integrity = "sha256-Kpz05aZR+EY26oAX3zIcU53inGPwcPlivq8tk+WyoqQ=",
    urls = ["https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download/rules_flutter-v1.3.0/rules_flutter-v1.3.0.tar.gz"])
archive_override(module_name = "ai_rules_dart", strip_prefix = "rules_dart-1.19.0",
    integrity = "sha256-O0ARCsYytRsR62pzT3oKv2sAbqE8RH3ls73Rb1I/JcY=",
    urls = ["https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download/rules_dart-v1.19.0/rules_dart-v1.19.0.tar.gz"])
flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")
flutter.toolchain(flutter_version = "3.47.9")
use_repo(flutter, "flutter_toolchains")
register_toolchains("@flutter_toolchains//:all")
```
Create `pubspec.yaml`, generate `pubspec.lock`, and wire `@deps`:
<!-- block: start-pubspec -->
```yaml
# pubspec.yaml
name: my_app
publish_to: none
environment: {sdk: ^3.13.0}
dependencies: {flutter: {sdk: flutter}}
dev_dependencies: {flutter_test: {sdk: flutter}}
```
<!-- block: start-pub -->
```sh
touch BUILD.bazel && bazel run @rules_flutter//flutter:pub -- get
```
<!-- block: start-module-pub -->
```sh
cat <<'EOF' >> MODULE.bazel
flutter.pub(name = "deps", lock = "//:pubspec.lock")
use_repo(flutter, "deps")
EOF
```
Add `lib/main.dart`, `test/widget_test.dart`, and `BUILD.bazel`, then run `bazel test //...`:
<!-- block: start-lib -->
```dart
// lib/main.dart
import 'package:flutter/material.dart';
class HelloApp extends StatelessWidget { const HelloApp({super.key}); @override Widget build(BuildContext c) => const MaterialApp(home: Scaffold(body: Text('Hello, Bazel!'))); }
```
<!-- block: start-test-src -->
```dart
// test/widget_test.dart
import 'package:flutter_test/flutter_test.dart'; import 'package:my_app/main.dart';
void main() => testWidgets('renders', (t) async { await t.pumpWidget(const HelloApp()); expect(find.text('Hello, Bazel!'), findsOneWidget); });
```
<!-- block: start-build -->
```starlark
# BUILD.bazel
load("@rules_flutter//flutter:defs.bzl", "flutter_library", "flutter_test")
flutter_library(name = "my_app", package_name = "my_app", srcs = glob(["lib/**/*.dart"]), deps = ["@deps//:flutter"])
flutter_test(name = "widget_test", package_name = "my_app", main = "test/widget_test.dart", deps = [":my_app", "@deps//:flutter", "@deps//:flutter_test"])
```
<!-- block: start-test -->
```sh
bazel test //...
```
A build of an app without `-c` is a debug build. The app that you ship needs `-c opt`, which compiles it whole and takes much more time and memory ([how to build an app on purpose](#building-an-app-on-purpose)).

On Linux, widget tests start from a framework that is compiled already. That takes 252 MB of disk and 100 to 175 MB of memory for each running test; to save it, add `build --@rules_flutter//flutter:test_snapshot_kind=core` to `.bazelrc` ([when to do that](#compiled-framework-snapshot)).

## New project

Create a project with `flutter create` (app, package, plugin or FFI plugin), then run the initializer from the project directory (or pass `--cwd=<path>`):

```sh
bazel run @rules_flutter//flutter:flutter -- create my_app
cd my_app
bazel run @rules_flutter//tools/init -- --dry-run
bazel run @rules_flutter//tools/init
bazel test //...
```

`init` finds the project kind from `pubspec.yaml`:

| Project kind | What `init` writes |
|---|---|
| App | The platform app targets and pins for detected platforms. |
| Package (no `lib/main.dart`) | A `flutter_library` and a `flutter_test` target for each `test/**/*_test.dart`. |
| Plugin | A `flutter_plugin` with its native library targets and a `flutter_test` target for each test file. The example app is ignored in `.bazelignore` until [#1501](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1501). |
| FFI plugin | A `flutter_plugin` with a `TODO` naming its `src/` folder for the native library, and a `flutter_test` target for each test file. The example app is ignored in `.bazelignore` until [#1501](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1501). |
| Module (add-to-app) | Nothing: refused with links to [Add-to-app iOS xcframeworks](docs/ios-add-to-app.md) and the [Android AAR section](#android-library-aar-for-a-native-host-app). |

`init` writes missing workspace files, prints snippets for existing files without overwriting them, runs `pub get` and Gazelle when configured, and changes nothing on a second run. Run the check `init` prints: `bazel test //...`, or, for an app without tests, a debug build that names the app. In a new project neither compiles the whole app: `init` tags the targets that do `manual` and prints their build commands apart. In a project that had its app targets before, `bazel test //...` still compiles a web app and the release apps whole, until you [add the tag to them](#building-an-app-on-purpose). For plain Dart projects use `bazel run @rules_dart//dart:init` instead.

## Next step

| Topic | Where to go |
|---|---|
| Android | [Android](#android), [`docs/android-model.md`](docs/android-model.md) |
| iOS | [iOS](#ios), [`docs/migrate-ios.md`](docs/migrate-ios.md), [`docs/apple-model.md`](docs/apple-model.md), [`docs/ios-pods-from-model.md`](docs/ios-pods-from-model.md), [`docs/swiftpm-user-guide.md`](docs/swiftpm-user-guide.md), [`docs/ios-release.md`](docs/ios-release.md), [`docs/ios-signing-ci.md`](docs/ios-signing-ci.md) |
| Web | [Web](#web) |
| Desktop | [macOS](#macos) ([`docs/macos-release.md`](docs/macos-release.md), [`docs/macos-notarization.md`](docs/macos-notarization.md)), [Linux](#linux) ([`docs/desktop-packaging.md`](docs/desktop-packaging.md#linux)), [Windows](#windows) ([`docs/desktop-packaging.md`](docs/desktop-packaging.md#windows)) |
| Migration guide | [Migration guide](docs/migrating.md), [Side-by-side file ownership](docs/side-by-side.md) |
| IDE setup | [IDE guide](docs/ide.md) |
| Coming from `flutter` CLI | [Command mapping and coding-agent notes](docs/cli-parity.md) |
| Troubleshooting | [Common error messages and fixes](docs/troubleshooting.md) |
| Release pipelines | [Play, TestFlight, fastlane, CI, and attestations](docs/release-pipelines.md) |

> **API stability.** What is public, how a name is deprecated, and what is experimental: [API stability](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/API-STABILITY.md).

## Why build Flutter with Bazel

If `flutter build` works for you, here is what Bazel adds:

- **Reproducible builds.** Every input is tracked, so the same source produces the same output on every machine.
- **Remote caching.** Build outputs are content-addressed and shared across a team. A change to one package rebuilds only what depends on it.
- **Remote execution.** Compile on cloud workers, and build macOS, Linux, and Android targets from one `bazel build`.
- **One build graph.** Flutter apps, backend services, Rust and C++ libraries, and infrastructure code live together with real dependency tracking.
- **Native code without a second build system.** Depend on `cc_library`, `rust_shared_library`, or `swift_library` targets directly. No CMake, Gradle, or CocoaPods.
- **build_runner as a Bazel action.** Code generators such as json_serializable and freezed run through rules_dart's `dart_build_runner`, cached and sandboxed like any other action.

## Contents

- [Quick start](#quick-start)
- [New project](#new-project)
- [Next step](#next-step)
- [Troubleshooting](docs/troubleshooting.md)
- [Getting started](#getting-started)
- [IDE guide](docs/ide.md): VS Code, Android Studio, IntelliJ, Neovim, Zed, and Xcode
- [BUILD files](#build-files): generating `flutter_library` and `flutter_test` targets with Gazelle
- [Migrating an existing app](docs/migrating.md) and [running side by side](docs/side-by-side.md)
- [Coming from `flutter` commands](docs/cli-parity.md): stock command mapping and notes for coding agents
- [Upgrading](#upgrading): the steps of an upgrade and one entry per breaking change
- [Flutter SDK versions](docs/flutter-sdk-versions.md): pins, custom releases, offline SDKs, mirrors
- [Dependencies](#dependencies): pub packages, [plugin support by platform](docs/plugin-support.md), build hooks, native code
- [Building for each platform](#building-for-each-platform): macOS, iOS, Android, Linux, Windows, web, cross-compiling, release permissions
- [Rules reference](#rules-reference): libraries, applications, tests, plugins, code generation, providers
- [The dev loop](#the-dev-loop): running apps, hot reload, driving an app from a script
- [Examples](#examples)

## Getting started

Moving an existing Flutter project? Run the project initializer after pasting the `MODULE.bazel` block from the release notes (or [MODULE.bazel](#modulebazel) below), then run your tests:

```sh
bazel run @rules_flutter//tools/init -- --dry-run
bazel run @rules_flutter//tools/init
bazel test //...
```

`init` reads `pubspec.yaml`, `pubspec.lock`, and your platform folders (`android/`, `ios/`, `macos/`, `linux/`, `windows/`, `web/` — filter with `--platforms=android,ios`), writes missing workspace files (`.bazelversion`, `.bazelrc`, `.gitignore`, `analysis_options.yaml`, and a root `BUILD.bazel` with `gazelle` plus app and pin targets per detected platform — debug and release Android apps, app targets using IDs from Xcode and CMake, and an Android pin that reads Gradle), prints snippets to add to any existing files without overwriting them, runs `bazel run @rules_flutter//flutter:pub -- get` when `pubspec.lock` is missing, and runs Gazelle when configured. For manual setup details, follow the [step-by-step migration guide](docs/migrating.md) and check [side-by-side file ownership](docs/side-by-side.md) to keep stock `flutter` and Bazel working together. To set up VS Code, Android Studio / IntelliJ, Neovim, Zed, or Xcode for a Bazel project, see the [IDE guide](docs/ide.md).

### Requirements

| Platform | What you need |
|---|---|
| All | Bazel 9 or newer. The rules download Flutter 3.47.9 themselves, the default (the line the rules' users are on; 3.47.7 stays selectable), or 3.50.4 (or 3.50.3 or 3.50.1), the current stable line, with `flutter.toolchain(flutter_version = "3.50.4")`, or 3.44.8, the 3.44 line (Dart 3.12.2; iOS builds use the CocoaPods model only) for apps not yet on 3.47, with `flutter.toolchain(flutter_version = "3.44.8")` (see [Flutter SDK versions](docs/flutter-sdk-versions.md#release-lines)). Need the stock `flutter` CLI (`flutter pub get`, pinning, `flutter_dev`, `flutter create`) without installing Flutter separately? Run `bazel run @rules_flutter//flutter:flutter -- --version` once to fetch and verify the pinned official archive (`git` on `PATH` is required). |
| macOS | Xcode, for `rules_apple` and `rules_swift`. |
| iOS | Xcode. The simulator needs no signing identity. A physical device does; see [Running on an iOS device](#running-on-an-ios-device). |
| Android | The Android SDK with the packages the pin names, the NDK among them, at `ANDROID_HOME`. `ANDROID_NDK_HOME` only for native code on the Dart side (FFI, `package:jni`), through `rules_android_ndk` 0.1.5 or newer. Without the SDK, the other platforms still build. See [Android](#android). |
| Linux | A C++ toolchain. From macOS, an LLVM cross-toolchain, x64 and debug builds only. |
| Windows | A Windows host with MSVC. From macOS or Linux, only the app's Dart side builds; see [Cross-compiling](#cross-compiling). |
| Web | Nothing extra. Compiling Dart to WASM or JavaScript is fully hermetic. |

> **Hot reload (`flutter_dev`).** `bazel build` and `bazel test` need no local Flutter installation, but the hot-reload dev loop (`@rules_flutter//tools/flutter_dev`) hands off to stock `flutter run` and `flutter attach`, so it requires a stock Flutter installation matching your pinned Flutter release (default `3.47.9`; see [The dev loop](#the-dev-loop)).

Run `bazel run @rules_flutter//tools/doctor` to check Bazel, Android SDK (`ANDROID_HOME`), and Xcode on this host without starting a build.

Which Flutter, Dart, Bazel, Xcode, Android Gradle plugin and JDK versions and which hosts are tested, how long each
stays supported, and which platforms are stable, beta or experimental:
[docs/SUPPORT.md](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/SUPPORT.md) (in the repository, not in the release archive).

### MODULE.bazel

`ai_rules_flutter` is released from [`SimpleSoftwareOrg/ai_rules_dart`](https://github.com/SimpleSoftwareOrg/ai_rules_dart), the repository that holds both modules, together with `ai_rules_dart`, which it builds on. Each module has its own tags and releases: `rules_flutter-v<version>` and `rules_dart-v<version>`. The notes of a `rules_flutter` release carry the block below with the archives' real versions and `integrity` hashes. Take both modules from that release with `archive_override` in your root `MODULE.bazel`; `<version>` is the `rules_flutter` release, `<dart-version>` the `rules_dart` release its notes name:

```starlark
bazel_dep(name = "ai_rules_flutter", version = "<version>", repo_name = "rules_flutter")
bazel_dep(name = "ai_rules_dart", version = "1.19.0", repo_name = "rules_dart")

archive_override(
    module_name = "ai_rules_flutter",
    urls = ["https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download/rules_flutter-v<version>/rules_flutter-v<version>.tar.gz"],
    integrity = "<sha256-... from the release notes>",
    strip_prefix = "rules_flutter-<version>",
)

archive_override(
    module_name = "ai_rules_dart",
    urls = ["https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download/rules_dart-v<dart-version>/rules_dart-v<dart-version>.tar.gz"],
    integrity = "<sha256-... from the release notes>",
    strip_prefix = "rules_dart-<dart-version>",
)

flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")
flutter.toolchain(flutter_version = "3.47.9")
flutter.pub(
    name = "deps",
    lock = "//:pubspec.lock",
)
use_repo(flutter, "deps", "flutter_toolchains")

register_toolchains("@flutter_toolchains//:all")
```

Keep the `ai_rules_dart` override in your root `MODULE.bazel` at or above the floor that rules_flutter's `MODULE.bazel` names in its `bazel_dep` on `ai_rules_dart`: an older one fails to load, on the first `@rules_dart` file it lacks. The release notes name the `rules_dart` release that is the floor. A Bazel Central Registry entry, when there is one, makes the `archive_override` blocks unnecessary.

Keep the root's `register_toolchains("@flutter_toolchains//:all")`: it makes the Dart SDK your Flutter release bundles the one that runs the rules' own tools, whatever order the `bazel_dep` lines are in, while a workspace without it that names `ai_rules_dart` before `ai_rules_flutter` runs them on rules_dart's standalone Dart SDK, which it downloads besides (a slower first build, still correct).

`flutter.toolchain` downloads the Flutter SDK and engine. `flutter.pub` reads your `pubspec.lock` and creates a repository, here named `deps`, with one target per package: `@deps//:flutter`, `@deps//:flutter_test`, `@deps//:collection`, and so on. See [Pub packages](#pub-packages).

Some platforms need one more repository from the same extension. Add it to `use_repo` when you build for that platform:

| Platform | Add to `use_repo` |
|---|---|
| macOS | `flutter_macos_engine` |
| iOS | `flutter_ios_engine` |
| Web | `flutter_web_sdk` |

Static analysis needs nothing extra. rules_dart's analysis resolves `dart:ui` in a `flutter_library`, `flutter_plugin`, `flutter_test`, or `flutter_web_app` through the `sky_engine` package, which those rules add to the analyzer's closure themselves. Their compiled output does not change. See [Static analysis](#static-analysis) for `.bazelrc` setup, `flutter_lints`, generated code, and `-D` defines.

### Upgrading

The steps of an upgrade (the new `MODULE.bazel` block, `pubspec.lock`, the pins, the stock Flutter), and what to
change in your files after each breaking change, are on one page:
[docs/upgrading.md](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/upgrading.md) (in the
repository, not in the release archive). Each release note links to it.

### Flutter SDK versions

The stock release is pinned by `flutter.toolchain(flutter_version = ...)`, and every SDK byte it downloads is verified against a sha256 recorded in `flutter/private/versions.bzl` — a missing checksum fails the fetch rather than accepting unverified bytes. Your root module's pin wins over any version a dependency requests.

Two extensions cover the rest. A root-registered custom release (an older stable, a rebuild, an enterprise engine) carries its own pinned checksums through `flutter.version`, and `flutter.toolchain(local_path = ...)` sources every repository out of a pre-extracted SDK on disk instead of the network. To mirror stock bytes, keep the stock version and point Bazel at the mirror with `--downloader_config` so the recorded checksums still verify everything. See [Flutter SDK versions](docs/flutter-sdk-versions.md).

#### Overriding `rules_dart`

`rules_flutter` uses APIs from [`ai_rules_dart`](https://github.com/SimpleSoftwareOrg/ai_rules_dart) (`@rules_dart//dart:defs.bzl` and `@rules_dart//dart:utils.bzl`) that are not in upstream's `rules_dart` releases on the Bazel Central Registry. Its floor is `ai_rules_dart` 1.19.0, released on GitHub under that module name with `repo_name = "rules_dart"`. The `archive_override` pair in [MODULE.bazel](#modulebazel) above is the supported setup; every downloaded byte is verified against its `integrity` hash.

To live at the heads instead of these releases (local development against a checkout of this repository), replace the two `archive_override` blocks with overrides onto your clone, which holds both modules. Because Bzlmod ignores module overrides in non-root modules, the overrides go in your root `MODULE.bazel`:

```starlark
bazel_dep(name = "ai_rules_dart", version = "1.19.0", repo_name = "rules_dart")

git_override(
    module_name = "ai_rules_dart",
    commit = "<a commit of SimpleSoftwareOrg/ai_rules_dart>",
    remote = "https://github.com/SimpleSoftwareOrg/ai_rules_dart.git",
    strip_prefix = "rules_dart",
)
```

with the matching `strip_prefix = "rules_flutter"` override (or a `local_path_override`, or `--override_module`) for `ai_rules_flutter` itself, as the `e2e/*` workspaces show.

### .bazelrc

No `.bazelrc` Java settings are required. The Android build, pin, install, signing, and check tools automatically transition to Java 17+ (`remotejdk_17`, tested on 17, 21, and 25) when `--tool_java_runtime_version` is unset or older than 17; existing `.bazelrc` lines at 17 or newer (`--tool_java_language_version=25`, `--tool_java_runtime_version=remotejdk_25`) continue to work unchanged, and your app's own Java/Kotlin targets can use e.g. `common --java_language_version=17` independently.

On Windows, one `.bazelrc` setting is recommended so Bazel creates real symlinks:

```bazelrc
# Windows only: lets Bazel create real symlinks (runfiles trees and SDK
# layouts use them where available) instead of falling back to copies.
startup --windows_enable_symlinks
```

Two more settings, both opt-in, shorten the wait before each build on Windows; see [what they save and what they cost](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_dart/docs/troubleshooting.md#windows-less-waiting-before-each-build).

Import `@rules_dart//dart:consumer.bazelrc` (recommended Bazel flags and conservative worker pool caps) from `.bazelrc`; on large workspaces also consider `dart/consumer_big_module.bazelrc`, or import `@rules_dart//dart:consumer_low_ram.bazelrc` on 4-8 GB hosts, which from rules_dart 1.8 on also saves 100 to 175 MB for each running widget test ([Compiled framework snapshot](#compiled-framework-snapshot)). See [Recommended Bazel settings](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_dart/README.md#recommended-bazel-settings) in rules_dart's README.

For iOS and macOS, a cache flag makes the first build several times faster (`e2e/hello_world`'s first iOS build: about 480 s to 133 s on 3 CPUs) at the cost of C-family `layering_check` on macOS: `common --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0`. See [A faster first build without a cache](docs/ios-build-cache.md#a-faster-first-build-without-a-cache) before you add it.

For local iOS and macOS Objective-C edits and pod builds, `flutter/dev.bazelrc` sets `build:dev --strategy=ObjcCompile=local` so Clang's implicit module cache survives between `ObjcCompile` actions (`--config=dev`, or `build --config=dev` in `.bazelrc.user`; 5.62 s to 3.44 s on a plugin edit and 41.94 s to 7.78 s on 62 clean pod compiles). Keep it out of CI and remote builds; see [Keeping the Objective-C module cache](docs/ios-build-cache.md#keeping-the-objective-c-module-cache).

In large Flutter-only workspaces that do not run `bazel build //lib:lib` for standalone `dart_library` VM `.kmod` artifacts, adding `common --@rules_dart//dart:library_vm_modules=false` to `.bazelrc` skips eager VM module registration on `dart_library` targets (`dart_binary` and `dart_test` targets still compile VM modules on demand).

### Your first app

Start from a project made with `flutter create`. It has `lib/main.dart`, a `pubspec.yaml`, and one folder per platform. rules_flutter reads those files as they are. You add a `BUILD.bazel`:

```starlark
load("@rules_flutter//flutter:defs.bzl", "flutter_application")
load("@rules_flutter//flutter:macos.bzl", "flutter_macos_app")

flutter_application(
    name = "my_app",
    main = "lib/main.dart",
    srcs = glob(["lib/**/*.dart"]),
    pubspec_srcs = glob(["assets/**"]),
    tags = ["manual"],  # see "Building an app on purpose"
    deps = ["@deps//:flutter"],
)

flutter_macos_app(
    name = "my_app_macos",
    application = ":my_app",
    bundle_id = "com.example.my_app",
)
```

`flutter_application` compiles the Dart code and bundles the assets. Each platform then has a macro, like `flutter_macos_app`, that wraps it in a runnable app.

When tests import the app, as `flutter create`'s `test/widget_test.dart` imports `package:my_app/main.dart`, put all of `lib/` in a `flutter_library` and give the app and the test only their `main`:

```starlark
flutter_library(name = "lib", package_name = "my_app", srcs = glob(["lib/**/*.dart"]), deps = ["@deps//:flutter"])

flutter_application(name = "my_app", main = "lib/main.dart", tags = ["manual"], deps = [":lib"])

flutter_test(
    name = "widget_test",
    main = "test/widget_test.dart",
    deps = [":lib", "@deps//:flutter", "@deps//:flutter_test"],
)
```

The library owns `lib/main.dart`, and the app takes its `main` from the library: the file compiles once, under `package:my_app/main.dart`, as `flutter build` compiles it. One source still belongs to one target: a file the app lists in `srcs` that the library lists too, or a `main` that only a library further down lists, fails the build, naming both targets.

Three attributes deserve a note:

- `package_name` is the `name:` field of `pubspec.yaml`, as for `flutter build`: in a project of a `flutter.pub` lock, an app, web app or test takes it from there, and another value fails. A `flutter_library` still names it. Outside such a project it defaults to the target's name (a test must set it).
- `pubspec_srcs` lists the files `pubspec.yaml` names: its assets, fonts and shaders. The pubspec says what the bundle holds, as it does for `flutter build`, including the Material icon font when it sets `uses-material-design: true`. See [Assets](#assets).
- `NOTICES` holds the project's own licence as stock's does: for an app, web app or test in a project's package whose `pubspec` is that package's `pubspec.yaml`, the project's `NOTICES` or `LICENSE` file (the tool's `LicenseCollector` looks for them in that order) is staged with the files the pubspec names.
- The package config the bundle reads holds the packages of the project's lock that its regular dependencies reach (`@<hub>//packages:main`): the `flutter.pub` hub whose lock is in the target's package or the nearest enclosing one, or else the hub the first of `deps` from one comes from. Dev dependencies are left out unless `deps` reach them, so building an app fetches and analyses no dev-only package, and `NOTICES` holds no dev-only package's licence. `pub_packages` overrides it: `@<hub>//packages` is every package of the lock, as `pub get` writes the package config, for a `NOTICES` with the dev dependencies' licences too, as stock's. An app with no package from a hub gets the packages of `deps`; then a regular dependency the pubspec names that `deps` do not reach fails the build, naming the target and the package to add to `deps`.

Bazel reads `pubspec.lock` and never writes it. If the project has none yet, write it with the toolchain the rules pin; no Flutter installation is needed (see [Regenerating pubspec.lock](#regenerating-pubspeclock)):

```sh
bazel run @rules_flutter//flutter:pub -- get
```

Until then the `flutter.pub` hub has no packages, and a build that uses one stops with that command.

Build it (a build without `-c` is a debug build), or run it with hot reload:

```sh
bazel build //:my_app_macos
bazel run @rules_flutter//tools/flutter_dev -- run --bazel-target=//:my_app_macos -d macos
```

The second command runs from the Flutter project directory and needs a stock Flutter installation matching the pinned Flutter release; see [The dev loop](#the-dev-loop).

### BUILD files

[Gazelle](https://github.com/bazelbuild/bazel-gazelle) generates `BUILD.bazel` files for Flutter and Dart packages using `@rules_dart//gazelle/dart`, including multi-package monorepos joined by `pub` `workspace:` lists or `path:` dependencies. See [`e2e/gazelle/`](e2e/gazelle/) for a complete worked monorepo with zero checked-in subpackage `BUILD.bazel` files.

Add `gazelle` to `MODULE.bazel` (at the `gazelle` version in `rules_dart`'s `MODULE.bazel`). When a monorepo mixes Flutter packages and pure-Dart packages that have a `test/` directory, also declare `pub.project(lock = "//:pubspec.lock")` so `dart_test` reads each pure-Dart package's directory and language version:

```starlark
bazel_dep(name = "gazelle", version = "<version>")

flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")
flutter.pub(name = "deps", lock = "//:pubspec.lock")
use_repo(flutter, "deps", "flutter_toolchains")

pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")
pub.project(lock = "//:pubspec.lock")
```

Enable Flutter rule generation with `# gazelle:dart_flutter_rules on` in the root `BUILD.bazel`:

```starlark
load("@gazelle//:def.bzl", "gazelle", "gazelle_binary")

# gazelle:dart_flutter_rules on

gazelle_binary(
    name = "gazelle_bin",
    languages = ["@rules_dart//gazelle/dart"],
    tags = ["manual"],
)

gazelle(
    name = "gazelle",
    data = ["@deps//flutter:plugins.json"],
    gazelle = "gazelle_bin",
    tags = ["manual"],
)
```

Run Gazelle to generate or update `BUILD.bazel` files, then test the workspace:

```sh
bazel run //:gazelle
bazel test //...
```

Check in CI that `BUILD.bazel` files stay up to date (`-mode=diff` exits non-zero when a new import or package leaves any `BUILD.bazel` out of sync):

```sh
bazel run //:gazelle -- -mode=diff
```

For each package whose `pubspec.yaml` declares `flutter: sdk: flutter` under `dependencies:`, Gazelle emits `load("@rules_flutter//flutter:defs.bzl", "flutter_library", "flutter_test")`, a `flutter_library` target beside `pubspec.yaml`, a `flutter_application` target (`<package>_application`, tagged `manual`; an existing target keeps its name and tags) when `lib/main.dart` defines `main()`, and a `flutter_test` target for every `test/**_test.dart` (including tests that import only `package:test`). Test targets are named by their relative path below `test/` without `.dart` (such as `a/x_test`), list reachable helper files under `test/` in `srcs`, and rely on `flutter_test`'s default `data` behavior for fixtures under `test/`. Pure-Dart packages in the same workspace continue to receive `dart_library` and `dart_test`.

- **App assets (`pubspec_srcs`).** For `flutter_application`, Gazelle reads `flutter:` `assets`, `fonts`, `shaders`, and `licenses` (both string entries and maps with `path`, `flavors`, and `platforms`), converts each directory entry to a non-recursive `<dir>/*` pattern plus any resolution-variant subdirectories (`2.0x/*`, `3.0x/*`, …), includes file variants, skips `packages/<name>/...`, and updates `pubspec_srcs` in place on subsequent runs. Set `# gazelle:flutter_pubspec_srcs off` to leave hand-written `pubspec_srcs` untouched.
- **In-repo plugins (`flutter_plugin`).** When `data = ["@deps//flutter:plugins.json"]` (or `@<hub>//flutter:plugins.json`) is passed to `gazelle`, packages declaring `flutter: plugin:` emit `flutter_plugin` with `plugin_platforms_json` plus any detected `flutter_linux_plugin_library`, `flutter_windows_plugin_library`, or `flutter_apple_plugin_library` targets instead of `flutter_library`. Without that file, Gazelle stops on such a package and writes no file (so `-mode=diff` fails too).
- **Monorepo and path dependencies.** Packages listed in the root `pubspec.yaml`'s `workspace:` entries or referenced via `path:` dependencies (including `path:` packages outside `workspace:`, multiple packages with the same folder basename resolved by pubspec `name:`, and unused workspace packages) resolve to their in-repo labels (`//<pkg>:<name>`), never `@deps//:<pkg>`. Hosted and Flutter SDK packages (`package:flutter`, `package:flutter_test`, `package:flutter_localizations`, plugins) resolve to `@deps//:<pkg>` (or the hub named by `# gazelle:dart_pub_deps_repo`).
- **Directives.** Key root or folder directives: `# gazelle:dart_flutter_rules on` (enable Flutter rules), `# gazelle:flutter_pubspec_srcs off` (disable `pubspec_srcs` updates on `flutter_application`), `# gazelle:dart_pub_deps_repo <hub>` (override hub repo name), `# gazelle:dart_test_kind dart_test` (emit `dart_test` instead of `flutter_test` below a folder; set `flutter_test` or empty to restore), `# gazelle:resolve dart <pkg> <label>` (override a package import target), `# gazelle:dart_build_runner <hub>` (with `data = ["@deps//build_runner:builders.json"]` on `gazelle(...)`), and `# gazelle:dart_split_limit N` (package splitting). See [`rules_dart`'s Gazelle reference](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_dart/README.md#build-file-generation-with-gazelle) for the full directive list.
- **Generated files.** Localization outputs declared by `l10n.yaml` (which `flutter_library` and `flutter_test` generate themselves) are excluded from `srcs`; `dart_build_runner` code generation (`build_runner_sdk_summary`) is supported when builder facts are passed to `gazelle`.
- **What Gazelle does not write.** Platform packaging targets (`flutter_android_app`, `flutter_ios_app`, `flutter_macos_app`, `flutter_linux_app`, `flutter_windows_app`, `flutter_web_app`), `flutter_integration_test` (files under `integration_test/` are skipped with a notice), and `l10n.yaml` rules are written by hand.
- **Preserved edits and `# keep`.** User-added attributes such as `size`, `tags`, `data`, and `resources` are kept on re-runs, and existing `dart_library` / `dart_test` / `flutter_library` targets transition cleanly to `flutter_library` / `flutter_test` / `flutter_plugin` (and back). Add a `# keep` comment on a target or attribute line when Gazelle must leave it untouched.

### Build modes

Bazel's compilation mode flag selects how the Dart is compiled:

| Flag | Mode | Dart compilation | Use it for |
|---|---|---|---|
| none (fastbuild) | Debug, or what [`fastbuild_mode`](#a-build-without--c) says | Kernel `.dill`, run by the JIT | Development, hot reload, tests |
| `-c dbg` | Debug | Kernel `.dill`, run by the JIT | Debugging native code (C++, Swift), and an app on a real iPhone |
| `-c opt` | Release | AOT native code, stripped | Production |
| `-c opt --@rules_flutter//flutter:profile` | Profile | AOT native code, stripped, with the Dart VM service | Measuring performance with DevTools |

Before rules_flutter 1.15.0 a plain `bazel build` was a release build. To ship an app, add `-c opt`. An Android app follows its `variant`, not `-c`.

In debug mode, a `flutter_application` embeds source text for `package:flutter` and its dependency packages by default so DevTools and IDE debuggers show source when stepping into framework or package code. Pass `--@rules_flutter//flutter:embed_sources=false` to omit non-entry source text for smaller, faster debug builds. `flutter_test`, profile, and release builds are unaffected; a Linux `flutter_integration_test` in a debug build is built as an application and follows the setting. The kernel of a `flutter_test` holds no source text of the packages it depends on, since each test process would load it: a failed `assert` in one of them names file, line and column, and `'<optimized out>'` in place of its condition. In a test that tracks widget creation (the default), `--@rules_flutter//flutter:embed_test_sources` puts the text in, for one run or in `.bazelrc` (experimental); each test then loads the source text of everything it links. The asserts of `package:flutter` do not quote their condition either way where tests start from a snapshot (Linux and macOS, unless `test_snapshot=false`). A debugger lacks the same text: see [Debugging a test](#debugging-a-test).

A debug `flutter_application` compiles its kernel modules in the configuration of a plain `bazel test`, whatever `-c` the build has. A `flutter_test` compiles the same modules (it tracks widget creation, as stock `flutter test` does), so `bazel test` and a debug build of the app compile each module once, unless the test sets `defines` of its own (see ADR 0003). Two equal `const` widgets written at different places are then not `identical`, and the errors of a widget name where it was created. A test with `track_widget_creation = False` compiles modules of its own, which the application does not share. One line in `.bazelrc` does that for every test that sets no `track_widget_creation`: `common --no@rules_flutter//flutter:test_track_widget_creation`. `package:flutter` comes [compiled in advance](#packageflutter-compiled-in-advance) either way; only a single test that says `False` while the setting is on, or `True` while it is off, compiles its own. With `-c dbg` or `-c opt`, on the command line or in `.bazelrc`, Bazel configures the dependencies of a tracked test twice, once for the test and once for the shared modules: leave `-c` out where you run tests. With `--experimental_output_paths=strip` as well, such a test uses the shared test part only with a rules_dart newer than 1.14.0; with 1.14.0 it links its whole program. In a tracked test, a library with a `select()` on the compilation mode takes the branch of a build without `-c`, and nothing warns; in an untracked one it follows the command line. The test's own `deps` always follow the command line.

Profile mode is `flutter run --profile`: release-speed code that still serves the Dart VM service, so DevTools can record timelines and CPU profiles. It has no hot reload. Profile uses its own engine and gen_snapshot on every platform, downloaded the first time a profile build needs them, because the engine refuses a snapshot compiled for a different mode. The flag needs `-c opt`, and the build fails if it is set with any other `-c`. Like upstream Flutter, there is no profile mode for the iOS simulator: build profile for a physical device. A `.bazelrc` config saves typing:

```
build:profile -c opt --@rules_flutter//flutter:profile
```

### A build without `-c`

`--@rules_flutter//flutter:fastbuild_mode` says what a plain `bazel build` of an app is:

| Value | A build without `-c` |
|---|---|
| empty (the default) | A debug build, the same app as with `-c dbg`. One line for each app says so |
| `debug` | The same, without that line |
| `release` | A release build, as before rules_flutter 1.15.0 |

Put your choice in `.bazelrc`. `init` writes this line for a new project:

```
common --@rules_flutter//flutter:fastbuild_mode=debug
```

In a debug build `bazel test //...` builds apps in debug too, and an app for a store or a tester needs `-c opt`. `-c dbg`, `-c opt` and the `variant` of an Android app do not read the setting.

The setting is about Flutter apps only. A `dart_binary` and native code (C++, Swift) follow Bazel's `-c`: in a plain build a `dart_binary` runs without asserts, and native code has less debug information than with `-c dbg`.

#### Leave out `-c dbg`

Build, run and test without `-c`. When the compilation mode changes between two commands, Bazel throws its analysis away and configures everything again. After `bazel build -c dbg //:my_app` the next `bazel test //...` pays for that, and so does the next build with `-c dbg`: after a small edit that is most of what Bazel itself does. `flutter_dev` builds without `-c` too, for the same reason.

So take `-c dbg` out of commands, scripts, editor tasks and `.bazelrc`. It is still right in three cases:

- to debug native code (C++, Swift) with its full debug information; with `flutter_dev`, `--bazel-arg=--compilation_mode=dbg`;
- for a debug app on a real iPhone;
- in a workspace with `fastbuild_mode=release`. `flutter_dev` then adds it by itself.

Any other flag that only one of two commands has does the same, `--@rules_flutter//flutter:android_abis` for example. Put such a flag in `.bazelrc`. `flutter_dev run` adds that one for a connected Android device: with the same value in `.bazelrc` nothing changes between the commands.

#### Rules of your own

In a `select()`, `@rules_flutter//flutter:debug` matches a debug build, whichever way it was asked for. `@rules_flutter//flutter:release` matches `-c opt` only, so a plain build that is a release matches neither: give the `select()` a `//conditions:default`.

#### What a debug build does not have

The size file of an app with `analyze_size = True` does not exist in a debug build. The app builds, and asking for the output group `analyze_size` fails and says to add `-c opt`. A `flutter_android_bundle` with `analyze_size = True` is a release build whatever `-c` says.

#### Shipping

So that no debug app goes out by accident:

- `flutter_macos_notarize` refuses a debug app when it runs.
- `flutter_dist`, `flutter_desktop_export` and `flutter_symbols_upload` refuse one that was built without `-c`. With `-c dbg` they take it.
- An app for a real iPhone fails to build without `-c`: iOS closes a debug app that is started from the home screen.
- `flutter_android_aar` and `flutter_ios_xcframeworks` are release builds whatever `-c` says.

A Flutter engine runs the code of its own mode only. So an app whose `flutter_application` was built in another mode than the app around it fails to build. That happens with a transition of your own around the `flutter_application` alone. Put it around the app (`flutter_linux_app`, `flutter_ios_app`, ...) and both follow it.

One case is not noticed: an `ios_application` or `macos_application` that you write yourself, with a transition around our framework target alone. `additional_contents` of a `macos_application` takes any file, and the rule of rules_apple does not know the mode of our framework.

A rule that is not ours (`pkg_tar`, `pkg_deb`, a `genrule`, a script that copies the web folder) cannot know. Guard such a target:

```starlark
target_compatible_with = select({
    "@rules_flutter//flutter:debug": ["@platforms//:incompatible"],
    "//conditions:default": [],
}),
```

`//...` then leaves it out of a debug build, and asking for it by name without `-c opt` fails.

### Building an app on purpose

A release build compiles the whole app at once, again after every edit of any of its files. A debug build compiles only the packages that changed (a web app is compiled whole there too, but once instead of twice). So ask for the one you need:

```sh
bazel build //:my_app_linux              # debug; the same for macOS, Windows and web
bazel build -c opt //:my_app_linux       # release
bazel build //:my_app_android            # debug: an Android app's `variant` decides, not `-c`
bazel build //:my_app_android_release    # release, with `variant = "release"`
```

`bazel-bin` points to the output of the last command. After `bazel build -c opt //:my_app_linux`, a `bazel test //...` can point the same path to the debug app. Copy a release from `bazel-bin` directly after its `-c opt` build, or ask for the path, which stays the same:

```sh
bazel cquery -c opt --output=files //:my_app_linux
```

Give `cquery` the same flags as the build: for an Android release that you build without `-c`, leave `-c opt` out. If your `.bazelrc` turns on the lint checks, their files are listed too.

`bazel test //...` builds every target that the pattern matches, not only the tests. Some of them compile the whole app even without `-c opt`: a web app, an Android app whose `variant` is a release, an AAR and an XCFramework. Tag these `manual`, and patterns pass over them. A desktop app needs the tag only if you do not want to link it in every run:

```starlark
flutter_application(name = "my_app", main = "lib/main.dart", deps = [":lib"])

flutter_android_app(name = "my_app_android_release", application = ":my_app", tags = ["manual"], variant = "release")

flutter_linux_app(name = "my_app_linux", application = ":my_app", tags = ["manual"])

flutter_windows_app(name = "my_app_windows", application = ":my_app", tags = ["manual"])

flutter_web_app(name = "my_app_web", package_name = "my_app", tags = ["manual"], deps = [":lib"])
```

The iOS and macOS apps are `manual` unless you set `tags`. A target that depends on a `manual` one still builds it.

`init` writes the tags for a new project. Gazelle tags a new `flutter_application`, which since rules_flutter 1.15.0 needs none: take the tag away, and `bazel test //...` checks that the app compiles. **Neither changes the tags of a target that is already there.** In an existing project add this line to each target of the kinds above (Gazelle keeps it):

```starlark
    tags = ["manual"],
```

If the target has `tags`, add `"manual"` to them. If a macro of your own makes the app, the tag goes to the app inside the macro.

**To see which apps `bazel test //...` compiles whole in your project**, ask Bazel, with the flags of your test command:

```sh
bazel aquery --noinclude_commandline --noinclude_artifacts \
  'mnemonic("Flutter(KernelCompile|Aot.*|Dart2.*)", deps(//... except attr("tags", "[\[ ]manual[,\]]", //...)))'
```

The lines with `Target:` name the apps. An empty answer means none, an error means that Bazel could not look. The command compiles nothing. In a large project it takes as long as the analysis of a build, and the next build with the same flags reuses that analysis.

- **A tagged app is still listed** when a target without the tag needs it, such as a `build_test` or a package. This names the targets to look at (an Android app of the debug variant among them does no harm):

  ```sh
  bazel query 'rdeps(//..., //:my_app) except attr("tags", "[\[ ]manual[,\]]", //...)'
  ```

- **`aquery` reads the `build` lines of `.bazelrc`, not the `test` lines.** If your `.bazelrc` says `test -c dbg`, pass `-c dbg`.
- **Test filters do not count.** An app that only `--build_tests_only` or a tag filter keeps out of your test command can be listed.

**If `bazel test //...` was your only check that the app builds**, name the app in CI from now on:

- On every pull request, `bazel test //...` and one debug build per code base, such as `bazel build //:my_app_linux`. It finds an app that no longer compiles or bundles.
- In the merge queue or once a night, the release builds you ship. Only they find what goes wrong in AOT compilation, R8 or signing.

**Do not put `test --build_tests_only` in `.bazelrc` for this** if it also turns on [static analysis](#static-analysis). The `dart_analyze` aspect checks the targets that the command builds by name, so with that flag it checks the tests alone: a finding in a library no longer fails `bazel test //...`, and nothing says so. A `manual` target is not analysed either, unless it is a member of a test group that the command builds, so keep the app's code in a `flutter_library`.

### `package:flutter` compiled in advance

The prebuilt tools carry `package:flutter` already compiled, so a first build of a `flutter_test` or of a debug app does not compile it (11 to 12 s faster on GitHub's Linux runners). Nothing has to be set up. It is used when all of these hold:

- Flutter 3.47.9 with `meta` 1.18.3 or 1.19.0 in your `pubspec.lock`, or Flutter 3.50.4 with `meta` 1.19.0, and the `flutter.pub` hub is named `deps`.
- No `--@rules_flutter//flutter:extra_dart_defines`, and no define of the test that `package:flutter` reads, such as `FLUTTER_APP_FLAVOR`. Other `defines` of a test do not matter.
- The test tracks widget creation, as it does by default. `--@rules_flutter//flutter:embed_sources=false` does not matter. With `--no@rules_flutter//flutter:test_track_widget_creation` it is the other way round: a second download, which Bazel makes with this setting only, serves the tests that do not. The release notes name a platform that lacks it. Before you build offline, run `bazel fetch` or `bazel vendor` with the same setting, best from `.bazelrc`: with another one Bazel says that the repository `rules_flutter_untracked_pack_...` is not there.
- A debug web application [built as modules](#web) takes a download of its own, about 11 MB, which Bazel makes only for such a build: no test, no phone app and no other web build fetches it. It is for applications that track widget creation, as they do by default, and the same goes for its name in the release notes and for an offline build (`rules_flutter_web_pack_...`).
- Bazel runs the compiler as a persistent worker (the default), and `--experimental_output_paths=strip` is not set.
- No `--worker_extra_flag=DartKernel=...` but `--worker-timing` and those that set how much the worker keeps in memory, so `consumer_low_ram.bazelrc` keeps it.

In every other case `package:flutter` is compiled as before. To see which happened, add `--worker_extra_flag=DartKernel=--worker-timing --worker_extra_flag=DartKernelBig=--worker-timing` and search the logs under `$(bazel info output_base)/bazel-workers/` for `prebuilt=`. `--repo_env=RULES_DART_TOOLS=source` builds every tool from source, and then nothing is compiled in advance.

### Static analysis

Enable `rules_dart`'s `dart_analyze` aspect in `.bazelrc` and wire your `analysis_options.yaml` (for example using `package:flutter_lints/flutter.yaml`) through `dart_analysis_options` and `dart_analysis_config`:

```yaml
# analysis_options.yaml
include: package:flutter_lints/flutter.yaml

analyzer:
  exclude:
    - "bazel-*/**"
    - "build/**"
```

```starlark
# BUILD.bazel
load("@rules_dart//dart:defs.bzl", "dart_analysis_config", "dart_analysis_options")

dart_analysis_options(
    name = "analysis_options",
    src = "analysis_options.yaml",
    deps = ["@deps//:flutter_lints"],
)

dart_analysis_config(
    name = "analysis_config",
    options = [":analysis_options"],
)
```

```bazelrc
# .bazelrc
test --aspects=@rules_dart//dart:analyze.bzl%dart_analyze
test --output_groups=+dart_analyze
test --output_groups=+dart_format
common --@rules_dart//dart:analysis_config=//:analysis_config
```

The `dart_analyze` aspect checks `flutter_library`, `flutter_plugin`, `flutter_test`, and `flutter_web_app` targets, and also checks `dart_library`, `dart_binary`, and `dart_test` targets. Those Flutter rules add `@flutter_sky_engine//:sky_engine` to `DartAnalyzableInfo` so `dart:ui` resolves without changing any compiled output. `flutter_application` itself does not carry `DartInfo` or `DartAnalyzableInfo`, so keep app code under `lib/` in a `flutter_library` dependency (as [`e2e/other_line/`](e2e/other_line/) does with `flutter_lints`) so `bazel test //...` checks it. See [`rules_dart`'s Static analysis and formatting](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_dart/README.md#static-analysis-and-formatting) for tags (`no-dart-analyze`, `no-dart-format`), `dart_fix`, and `baseline` ceilings.

- **Generated code (`gen-l10n` and `build_runner`).** `dart_analyze` and `dart_format` check only Bazel source files (hand-written files where `is_source` is true) and never rewrite generated outputs with `dart_fix`. Generated `.dart` files listed in `srcs` (such as `:lib/routes.g.dart` from `dart_build_runner` or a custom `run_binary` generator) are staged so hand-written imports and `part` directives resolve, while being excluded from direct lint checking and formatting. For `l10n.yaml`, `l10n_attach` creates the private `_gen_l10n` (`flutter_gen_l10n`) and `_l10n` (`flutter_library`) targets and adds `:_l10n` to `deps` (dropping any in-tree stock `gen-l10n` paths from a list `srcs`): `_l10n` owns only generated files and is skipped by analysis and format checks, while dependents resolve `package:<name>/l10n/...` against it (and `flutter_gen_l10n` formats its outputs with `analysis_options.yaml`'s `formatter:` settings when `format: true`, the default). If you instead commit generated files (`gen_l10n = False`, or checked-in `*.g.dart` files) as regular source files in `srcs`, `dart_analyze` and `dart_format` check them unless excluded in `analysis_options.yaml` or baselined.
- **Missing `-D` defines.** Static analysis and `dart_fix` receive no `-D` defines (`defines`, `dart_defines`, `extra_dart_defines`, `flavor` / `FLUTTER_APP_FLAVOR`, `FLUTTER_VERSION`, or `FLUTTER_BUILD_NAME`). `String.fromEnvironment`, `bool.fromEnvironment`, and `int.fromEnvironment` evaluate to their `defaultValue` during analysis (as in stock `dart analyze` and `flutter analyze`), so lints that inspect constant values (such as `avoid_redundant_argument_values`) can misfire on arguments or branches supplied by defines at compile time. Always review `dart_fix` diffs on code reading environment defines, and use targeted `// ignore:` comments or a `dart_analysis_config.baseline` entry where appropriate.
- **IDE sync.** Run `bazel run @rules_flutter//flutter:ide` to write `.dart_tool/package_config.json`, `.dart_tool/package_graph.json`, and generated-source links (including gen-l10n localizations) across Flutter and Dart packages without compiling kernels or apps (see [IDE setup](#ide-setup)). Bazel stages only the `analysis_options.yaml` files listed in `dart_analysis_config.options`; list every `analysis_options.yaml` in the repo (and use `gazelle -mode=diff` in CI if using Gazelle) so IDE analysis and Bazel `dart_analyze` stay in sync. See [Side-by-side `analysis_options.yaml`](docs/side-by-side.md#analysis_optionsyaml).

## Dependencies

### Pub packages

`flutter.pub` turns `pubspec.lock` into Bazel targets. Every package in the lock gets a target in the hub repository: `@deps//:collection`, `@deps//:url_launcher`, `@deps//:flutter_test`. List them in `deps` like any other target:

```starlark
flutter_application(
    name = "my_app",
    package_name = "my_app",
    main = "lib/main.dart",
    deps = [
        "@deps//:flutter",
        "@deps//:collection",
        "@deps//:url_launcher",
    ],
)
```

`flutter.pub` plans the lock with rules_dart's pub planner, the one `pub.from_lock` uses: the first evaluation asks each hosted package's server for the locked version's metadata (`<url>/api/packages/<name>/versions/<version>`; the full listing `<url>/api/packages/<name>`, what `dart pub get` reads, when the server does not serve that; the archive only when it has neither), records the dependency names it learns as lockfile facts, and later evaluations make no request. Each package gets its own repository, which fetches only its own archive and checks its pubspec against the planned names, so adding or removing a package refetches no other package. A module that ships a lock to its users can ship its plan with it, `flutter.pub(plan = ...)`, written by `bazel run @rules_dart//dart/pub/plan -- write --lock <pubspec.lock> --out <plan.json>`: its users then plan it with no request at all.

A pub package that is a Flutter plugin arrives as a plugin target, and the platform macros register it and build standard layouts automatically. Plugins that rely on Gradle/CMake scripts, CocoaPods resources or vendored frameworks, FFI sources in `src/`, or SwiftPM dependencies need a pinned model, an overlay, or a workaround: see [Plugin support by platform](docs/plugin-support.md). On Android a plugin's Kotlin and Java are not built from the pub repositories: the app's Android side comes from its pinned Gradle model, which holds each plugin's own Gradle project and the registrant the Flutter tool wrote, so the app has the plugins of its `pubspec.yaml`, as a stock build does.

No Gradle file is read by the pub layer or by any rule: an iOS-, macOS-, web- or Dart-only build resolves the hub without touching a plugin's Android directory.

Permissions a plugin declares in its own manifest, such as `record_android`'s `RECORD_AUDIO`, reach the app's manifest as they do under Gradle. You don't need `--merge_android_manifest_permissions`.

### Federated plugins

Federated plugin resolution follows Flutter's `resolvePlatformImplementation` rules per target platform. A plugin is **direct** when the application's own code depends on it: its `flutter_plugin` or pub-package target is in the `deps` of the `flutter_application` itself, or in the `deps` of a first-level library the application owns. The plugin dependencies of a third-party pub package never make a plugin direct, because Flutter counts only the dependencies of the application's own pubspec. A plugin reached only through deeper dependencies is not direct. A plugin reached both ways is direct, whatever order `deps` lists them in: the direct mark is the shallowest depth over all paths, and deduplication by name never loses it.

For one umbrella and platform, resolution follows Flutter's order and nothing else:

1. **Single candidate**: Exactly one candidate implementation is registered.
2. **Direct candidate**: Else the one candidate that is direct is registered, and the other candidates and the default are not. An umbrella that implements itself inline counts as a candidate, and yields to a direct alternative.
3. **Endorsed default**: Else the endorsed `default_package` is registered, when it is one of the candidates. A default that is not among the candidates is never invented.
4. **Error**: Else a build-time error names the umbrella, the platform, and every candidate.

Two or more candidates that are direct (conflicting direct implementations), and several candidates without a default and none direct, fail closed with an error naming the umbrella, the platform, and every candidate. A plugin set with no federated plugin resolves to the same list in the same order as before.

### Path dependencies

A `path:` entry with `relative: true` in the lock is resolved against the lock file's own directory and linked into a `flutter_pub_path_package` spoke as a tree of symlinks, so the workspace never copies the package. The entry is accepted only when the lock's `relative` marker is true and its path is workspace-relative: any other marker (false, missing, empty) and any absolute path fail the extension evaluation naming the hub and the package. The spoke links only what its generator reads or exposes — `lib/`, the pubspec, hook scripts, declared assets, fonts, and shaders (plus each shader's own directory), and the plugin's declared platform directories — parsed from the package's own `pubspec.yaml` and mirrored one file at a time into real repository directories. `example/`, `build/`, `.dart_tool/`, dot-directories, undeclared files, and the package's own BUILD files stay unlinked (skipped subtrees are not even watched), so machine-local output such as `example/build/` or a `.plugin_symlinks` cycle can never affect the fetch; every directory in the spoke is real: each symlink is a single file, and a directory reaching the link step fails the fetch, so the generated BUILD files land in the spoke, never in the user's source tree. Every linked file and directory is watched, so adding, changing, or removing one refetches the spoke; without the watch, files added inside nested asset directories would stay invisible until something else retriggered the fetch. A source symlink resolving to the package or one of its ancestors fails the fetch naming the package and the link, and the package directory itself, any of its parent components, or any replicated symlink resolving outside the workspace's real root fails the fetch naming the package, the offending path, and its real path — host bytes can never enter the bundle. A path that escapes the workspace, or resolves to the workspace root itself, fails the extension evaluation rather than symlinking outside the workspace. The package's pubspec `name` and `version` must match the lock entry, since overlays and code assets are selected by lock name and version; a mismatch fails the fetch naming the hub, the lock key, and both values. A shader's `#include` siblings are linked only from the declared shaders' own directories, so `example/build/` output can never become an include. A path plugin's `android/build.gradle*` is translated exactly as a hosted plugin's: `android_maven_deps` and `android_maven_ignore` from `flutter.pub` apply to it too.

The lock must belong to the root module. A `relative: true` path resolves in the lock-owning module, and module-extension label attributes already resolve in the defining module while the spoke's `workspace_root` is always the root module, so a lock owned by a non-root module has no repository-local root to resolve against; resolving it in the consumer workspace would silently link the wrong directory. A path dependency locked by another module therefore fails the extension evaluation, naming the hub, the package, and the owning module — declare the `path:` dependency in the root module's own lock instead.

### Other dependency sources

`flutter.pub` serves every entry of the lock from where `flutter pub get` took it, on rules_dart's pub planner: a hosted package from its server (pub.dev or any other, the archive from the listing's `archive_url`), a `git` package from the commit `resolved-ref` names at its `path` (the `ref`, a branch say, is not read), a `path` package as above, and an `sdk` package from the Flutter SDK (`flutter`, `flutter_test`, `flutter_driver`, `flutter_localizations`, `flutter_web_plugins`, `integration_test`, `flutter_goldens` and `fuchsia_remote_debug_protocol`; `sky_engine` comes with the toolchain). `dependency_overrides` and `pubspec_overrides.yaml` need nothing of their own: the lock holds the overriding entry with its source. Any other `sdk` package, any other `source`, and a path outside the workspace fail the extension evaluation naming the hub, the package and what to do. A server that needs a token gets it from a Bazel credential helper, the same way as for `pub.from_lock`; see rules_dart's `docs/pub.md` (Private servers and tokens). `e2e/pub_sources` builds an app with a git package from a repository subdirectory and a path plugin.

### Plugin overlays

When a package's generated BUILD file is not what you need, an overlay replaces it. Name a tree of `<package>/<version>/BUILD.bazel.tpl` files with `flutter.plugin_overlays(roots = ["//overlays:BUILD.bazel"])`; `<version>` may be `1.2.3`, `1.2`, `1`, or left out, and the most specific one present wins. `{PKG}`, `{VERSION}`, `{LANGUAGE_VERSION}`, `{HUB_NAME}` and `{DEPS}` in the template are filled in for the locked package. User roots registered via `flutter.plugin_overlays` are consulted ahead of the bundled `ext/` overlays below, so a user overlay always overrides the built-in one.

`ext/` in this repository holds the overlays rules_flutter ships:

| Overlay | Version | What it provides |
|---|---|---|
| `ext/audio_session/0/` | `0.x` | Explicit `AVFoundation` framework dependency on iOS and macOS |
| `ext/flutter_inappwebview_ios/1/` | `1.x` | Compiles `WebView.storyboard`, links Apple SDK frameworks, and wires `OrderedSet` (reusing `swiftpm_model`'s `OrderedSet` when present) on iOS |
| `ext/jni/1/` | `1.x` | Compiles `libdartjni.so` with `cc_library` / `cc_shared_library` for Android |
| `ext/objective_c/9/` | `9.x` | Compiles `objective_c.dylib` code asset on iOS |

An overlay for a plugin declares a `flutter_plugin` and states the plugin's per-platform metadata in `plugin_platforms_json`, a JSON string in one of two shapes, which give the same plugin:

```starlark
# Flat, as the hub writes it. `implements` may be spelled `__implements__`.
plugin_platforms_json = json.encode({
    "android": {"package": "com.example.camera", "pluginClass": "CameraPlugin"},
    "ios": {"pluginClass": "CameraPlugin"},
    "implements": "camera",
}),

# The pubspec's own `flutter.plugin` block, copied as it is.
plugin_platforms_json = json.encode({
    "platforms": {
        "android": {"package": "com.example.camera", "pluginClass": "CameraPlugin"},
        "ios": {"pluginClass": "CameraPlugin"},
    },
    "implements": "camera",
}),
```

The implements key is optional. Platform names are `android`, `ios`, `linux`, `macos`, `web` and `windows`, each an object of that platform's pubspec keys (`pluginClass`, `dartPluginClass`, `package`, `fileName`, `default_package`, `ffiPlugin`). Any other key (a misnamed platform such as `mac`), a mix of the two shapes, or a platform that is not an object fails analysis, naming the plugin and both shapes. A platform the pubspec names that Flutter does not build for, such as a fork's `ohos`, is left out of the generated targets.

### Breaking a repository cycle

When pub resolves two packages that depend on each other — `dio` and `dio_web_adapter` are the common pair — one Bazel repository per package forms a repository cycle: `flutter.pub` creates a spoke for each, and each spoke names the other's spoke in `deps`. `flutter.pub` now merges pub dependency cycles into a single spoke automatically, so `cycle_breaks` is no longer needed for cycles (and remains only as an optional edge-dropping override when explicitly desired). `cycle_breaks` drops only the named spoke-to-spoke edges; both packages still get their spokes, hub aliases, and `android:all_android_plugin_libs` entries.

```starlark
flutter.pub(
    name = "deps",
    lock = "//:pubspec.lock",
    cycle_breaks = {"dio": ["dio_web_adapter"]},
)
```

Each key and listed dependency must name a package in the lock: a key that does not is rejected at extension evaluation, naming `flutter.pub(cycle_breaks = ...)` and the entry. A listed dependency the key's own `pubspec.yaml` does not declare fails the evaluation with the same naming. An empty list drops nothing.

Dropping an edge is safe only when the dependency is reached through a conditional import for a platform this build does not target: the Dart code that needs it is not compiled, so the missing edge removes only the Bazel repository cycle. If the build does target that platform, the break removes a library the code needs and the build fails.

### Assets

The app's `pubspec.yaml` says what its asset bundle holds, as it does for `flutter build`: assets and their resolution variants, platform- and flavor-conditioned entries, fonts, shaders, transformers and `uses-material-design`. One action per app writes the bundle with the Flutter tool's own code; list the files the pubspec names in `pubspec_srcs`. A pub package's assets reach the bundle when the app's pubspec depends on the package, as under `flutter build`. See [Assets](docs/assets.md) (including [pubspec.yaml and BUILD: who reads what](docs/assets.md#pubspecyaml-and-build-who-reads-what), and what moves out of BUILD files).

### Android from the Gradle model

An app's Android side is its stock Android project (`android/`), built from a pin file that Gradle
writes once (`bazel run //:android_pin`): one library per plugin project, one import per Maven
artifact by hash, AGP's own tools (D8, R8, the manifest merger, aapt2, the signer, bundletool). Debug
builds as split APKs for the edit loop and as one APK equal to `flutter build apk --debug`, profile
and release APKs, one APK per ABI, and app bundles are variants of that one project. BOMs, kapt, KSP
and any Maven coordinate work, because Gradle resolved them. No Gradle file is read by the rules,
and no Gradle runs in a build. See [docs/android-model.md](docs/android-model.md).

### iOS native (SwiftPM) dependencies

An iOS app whose plugins use SwiftPM packages is built from a model that SwiftPM itself evaluated (`bazel run //:swiftpm_pin`, `flutter.pub(swiftpm_model = ...)`): it needs no digest by hand and builds packages that the reader below refuses, such as those with resources or binary targets. See [iOS plugins with Swift Package Manager](docs/swiftpm-user-guide.md). `swift_package_product_deps` (below) stays for both ways.

**Deprecated:** the rest of this section, the reader of `Package.resolved` (`swift_package_resolved`, `swift_package_sha256`, `swift_package_build_files`), reads 4 of the 20 packages measured in [docs/swiftpm-model.md](docs/swiftpm-model.md). It keeps working in 1.x and prints nothing, because it is still the only pinned way for macOS plugins until a macOS model exists; it goes away in 2.0.0. An iOS app uses `swiftpm_model` instead, or `apple_model.pin` if it builds its plugins with CocoaPods.

An iOS app's SwiftPM pins (`ios/.../xcshareddata/swiftpm/Package.resolved`, versions 2 and 3) become one spoke repository per pin, holding the pinned sources and a BUILD file translated from the package's `Package.swift`:

```starlark
flutter.pub(
    name = "deps",
    lock = "//:pubspec.lock",
    swift_package_resolved = "//ios/Runner.xcworkspace/xcshareddata/swiftpm:Package.resolved",
    swift_package_sha256 = {
        "bigint": "55fc8a63f655a09d9216f2c9bc062c508f98d4eca4b8ebefaf295a3ea4ac8f22",
    },
)
```

Every pin needs a `swift_package_sha256` entry: the SHA-256 of the source archive the pin resolves to, `https://github.com/<owner>/<repo>/archive/<revision>.tar.gz` from its `location` and `state.revision`. Compute it with `curl` plus `sha256sum` over that URL. A pin without an entry still gets a spoke, but its fetch fails before any download — `has no `swift_package_sha256["bigint"]` entry: download <url> and record its SHA-256 digest` — because an unpinned download would otherwise bake one machine's bytes into every build. The spoke is named `<hub>__swiftpm-<identity>` (for example `@deps__swiftpm-bigint`), and each `.library` product is a target of that name: an `alias` when the product has one target (even under another name), a `swift_library_group` otherwise.

A product can also come from a Bazel target you already build, with no pin at all. Map `<identity>:<product>` to that target with `swift_package_product_deps`:

```starlark
swift_library_group(
    name = "firebase_analytics_product",
    deps = ["//third_party/firebase:analytics"],
)

flutter.pub(
    name = "deps",
    lock = "//:pubspec.lock",
    swift_package_product_deps = {
        "firebase-analytics:FirebaseAnalytics": "//:firebase_analytics_product",
    },
)
```

A key's identity half is written in lowercase (`[a-z0-9._-]+`; an uppercase key is refused) but compared case-insensitively against the plugin's manifest, so `bigint:BigInt` matches a manifest that spells the package `BigInt`. The product half matches exactly as the plugin's `Package.swift` spells it. Labels resolve in the module that writes the tag, like `lock` and `swift_package_resolved`. A mapped product needs no `swift_package_resolved` file, no `swift_package_sha256` entry and no translatable manifest: the plugin links the mapped label instead of a `<hub>__swiftpm-<identity>` spoke, and a hub may mix mapped and pinned products. When a product is not mapped and has no pin, the refusal ends with `Map it with flutter.pub(swift_package_product_deps = {"<identity>:<product>": "<label>"}).`; a pin that exists but cannot be fetched keeps its own checksum reason without that hint.

Only the translatable manifest subset parses: the `// swift-tools-version:X[.Y[.Z]]` first line, `import PackageDescription`, and one literal `let package = Package(...)` with `name`, `platforms`, `products` (`.library` only; executable and plugin products are dropped), `dependencies` (`.package` with `url:`, `id:`, `path:` and optionally `name:`; `from:`/`exact:`/`branch:`/`revision:` are ignored), `targets` (a regular `.target` with `name:`, `dependencies:`, `path:`, `exclude:`, `sources:`, `publicHeadersPath:`, `cSettings:`, `cxxSettings:`, `swiftSettings:`, `linkerSettings:`; a `.testTarget` keeps only its name and is ignored), `swiftLanguageVersions`/`swiftLanguageModes`, and `cLanguageStandard`/`cxxLanguageStandard`. A product's targets seed reachability; same-package string, `.target(name:)` and `.byName(name:)` dependencies are followed (matching case-insensitively, since `Package.resolved` lowercases the identity), `.product(name:package:)` resolves against the manifest's `.package` declarations (by `name:` first, else by the url's last path segment, case-insensitively) and must be pinned in `Package.resolved`. A product naming a test target, or a target depending on one, fails the fetch. Each reached target becomes a `<target>_lib` `swift_library` with the SwiftPM `c99name` module name, `package_name` for tools 5.9+, `-swift-version` from the declared modes (else Swift 6 for tools 6.0+, 5 for 5.x, 4.2/4 for those tools), and explicit `srcs` collected at fetch from the target dir (`path:`, normalized the way SwiftPM does so `.` is the package root, or the first existing `Sources/`, `Source/`, `src/`, `srcs/` subdirectory). A reached target whose sources are all C-family (`.c`, `.m`, `.mm`, `.cc`, `.cpp`, `.cxx`, headers, at most one `module.modulemap`) becomes a `<target>_lib` `cc_library` — `objc_library` when it holds `.m`/`.mm` — under the same `c99name` module name: any mix of C, C++, Objective-C and Objective-C++ sources translates to that one library, the way SwiftPM builds such targets. Public headers are the headers under the `publicHeadersPath:` directory, else under `include/`; an explicit `publicHeadersPath: ""` or `"."` names the target directory itself, while an absent argument keeps `include/`; a header there stays public even when `sources:` does not list it, since `sources:` only drops the automatic compile rule; every other header is private, compiling with the target's own sources in `srcs` but invisible to dependents. The module map follows SwiftPM's order: a `module.modulemap` in the public headers directory is used as-written, else `<public>/<c99name>.h` is the umbrella header, else `<public>/<c99name>/<c99name>.h`, else the public headers directory itself is the umbrella directory, with header paths relative to the map file; the map, explicit or generated, reaches Swift importers through a `swift_interop_hint`, so the one map Swift and clang use is SwiftPM's, while a target with no public headers is link-only and gets no hint. Per-target settings translate too: `.define` becomes `-Dname`/`-Dname=value` (`copts` for `cSettings`, `cxxopts` for `cxxSettings`, and `copts` for Swift ones, so it applies to the declaring target only and a `cSettings` define reaches `.c`, `.m` and `.mm` alike), `.headerSearchPath` becomes a search path on a target-local private-headers helper reached through `implementation_deps` (never an `includes` entry that reaches dependents; the public-headers directory still propagates), `cSettings`/`cxxSettings` on a Swift target reach its Clang importer the way SwiftPM passes them (`.define` as `-Xcc -D...` in `copts`, `.headerSearchPath` as a search path on a `<target>_search_paths` helper in `private_deps`, with the headers and module maps under it as `swiftc_inputs`), `.enableUpcomingFeature`/`.enableExperimentalFeature` become `-enable-upcoming-feature`/`-enable-experimental-feature` compiler flags, and `.linkedFramework`/`.linkedLibrary` become `-framework <name>`/`-l<name>` link flags. Any setting or dependency gated on `.when(platforms:)` becomes a `select()` on the target OS, keeping the `.iOS`/`.macOS` arms and ignoring any other listed platform (a list naming neither drops the entry on both platforms); a target mixing Swift and C-family sources fails the fetch naming the package and the target, as do assembly sources (`.s`, `.S`) naming the file, `.unsafeFlags` and any other setting kind naming the package, the target, the setting kind and the line (flags SwiftPM does not model would otherwise leak into the build), a feature setting on a C-family target, and any condition but `.when(platforms: [...])` — a `configuration:` condition or any other condition key fails the fetch naming the condition, the package and the target.

A top-level string constant folds when it is exactly one of three literal forms: `let <name> = "<value>"`, `let <name>: Version = "<value>"` or `let <name>: String = "<value>"`. A later statement may use it wherever the parser expects a string literal — a bare identifier argument value such as `url: someUrl`, `from: someVersion` or `.define(..., to: someValue)`, or a whole `\(<name>)` inside a string — and the constant must be declared before its use. The declaration statement is dropped and the use is replaced by the constant's source text. A manifest that picks a name from the environment folds too, the way `firebase_analytics` 13 picks its product: `let <flag> = ProcessInfo.processInfo.environment["<NAME>"] != nil` (or `== nil`) followed by `let <name> = <flag> ? "<a>" : "<b>"` (or `!<flag>`), with `import Foundation` allowed for it. The build reads the variable as unset, so it takes the branch a stock build without the variable takes (`FirebaseAnalytics`, not `FirebaseAnalyticsCore`). When the variable is set in the repository environment (the shell or `--repo_env`), the fetch refuses instead of silently taking the unset branch, naming the variable and the package; to link the other branch, list the plugin's native dependencies with `apple_plugin_deps` (`swift_package_build_files` for a package manifest). Every other declaration is still refused: a `var`, a function, a `let` array, any other computed `let` (a ternary on anything but such a test, a member access, a call), any other `ProcessInfo` use, and any other interpolation. A refused plugin manifest says to list its native dependencies with `flutter.pub(apple_plugin_deps = {"<plugin>": "<label>"})`; a refused package manifest says to replace its translation with `flutter.pub(swift_package_build_files = {"<identity>": "<label>"})`.

A pub plugin (hosted or path) that ships `ios/<pkg>/Package.swift` — or the shared `darwin/<pkg>/Package.swift` — links its products the same way: the spoke reads the manifest with the same parser, finds the library target whose sources the platform builds, and resolves its `.product(name:package:)` dependencies (matched as above, case-insensitively) to `@<hub>__swiftpm-<identity>//:<product>` labels on both backends' `flutter_apple_plugin_library` targets. The plugin's own same-package targets build too: every target its `.library` product lists, and every target the primary target reaches through same-package dependencies, becomes `<pkg>_apple_<plat>__<c99name>` — a `swift_library` for a Swift target, an ObjC-only `objc_library` for a C-family target — while the primary library depends on them. A same-package dependency gated on `.when(platforms:)` is followed only on its listed platforms, so each platform's libraries build only the targets that platform needs. Target settings translate the same way (`exclude:`, `publicHeadersPath:`, `.headerSearchPath`, `.define` and `.when(platforms:)`; a Swift target's `cSettings`/`cxxSettings` reach its Clang importer as `-Xcc -D...` and a `private_includes` search path), and so do the primary target's own: its `cSettings` and `cxxSettings` reach every C-family compile of the primary library, as SwiftPM gives them to `.c`, `.m` and `.mm` alike (`.define` in `objc_copts`, `.headerSearchPath` in `private_includes`, a `-I` of that compile only), or its Swift compile as for a Swift sibling, so `firebase_messaging`'s `@LIBRARY_NAME` compiles without `apple_plugin_defines`; a program-style manifest the parser cannot read keeps contributing none. `resources:` stays skipped, and a reached `binaryTarget` fails with `binary targets in plugin manifests land in POD-10`; a missing target directory fails naming the plugin, the target and the directory. The resolved file and the hub's checksum table are constant labels on every pub spoke but are read only when the package actually ships a manifest, so adding, removing or re-checksumming a pin re-fetches only the spokes that read them; a pure-Dart spoke keeps its marker. A product `condition:` of `.when(platforms: [.iOS])` (or `.macOS`) links only for that platform; any other platform, a non-`when` condition, or a trait fails the fetch. Hub-side target dependencies carry the same rule: a `.when(platforms:)`-gated dependency becomes a `select()` on the target OS, and anything else fails naming the condition, the package, and the target. Same-package dependencies are skipped, and so is the plugin template's `FlutterFramework` path product (Flutter's own linking covers it; a `FlutterFramework` resolving to anything but the template path package is not skipped). Refusals name the plugin, its manifest, and the fix: a `.product(package:)` naming no declared package, matching a declaration with no url or id, a local path dependency, or an unusable url segment fails the fetch; a product whose package is not pinned in the hub's `Package.resolved` fails naming the missing identity (`... which is not pinned in the hub's Package.resolved (...): re-resolve the app with Xcode ...`); an unfetchable pin fails the plugin's own fetch with the same checksum refusal, naming the plugin, its manifest and the missing `swift_package_sha256` entry before any archive download; a manifest the parser cannot read fails when it declares `.package(` dependencies; and a hub with no `swift_package_resolved` fails any plugin that declares SwiftPM packages. `e2e/integration_ios` proves the link end to end: the `spm_bigint_plugin` path plugin's manifest depends on BigInt 6.0.1, `//:plugin_spm_test` now asserts the define reached both compiles and that the simulator computes `1267650600228229401496703205376 0 PLUGIN_FLAG`, the `spm_graph_plugin` path plugin's manifest depends on swift-algorithms 1.2.0 (whose `RealModule` product dependency pulls in swift-numerics 1.0.2, down through its C `_NumericsShims`), `//:plugin_spm_graph_test` asserts the simulator computes `6 2.718281828459045`, the `spm_objc_plugin` path plugin's Swift target imports a class from its separate ObjC target and `//:plugin_spm_objc_test` asserts the simulator computes `149`, and the full-matrix workflow queries the unpinned twin spoke and asserts the refusal.

Anything else fails the fetch instead of mistranslating: a version 1 resolved file, malformed JSON, a pin whose `kind` is not `remoteSourceControl`, whose `location` is not a GitHub repository (`https://github.com/<owner>/<repo>` with or without `.git` in any host letter case, or `git@github.com:<owner>/<repo>.git`), whose `state.revision` is missing or not a 40-character commit hash, or without a `swift_package_sha256` entry (each still gets a spoke, but its fetch fails before any download, naming the fix), the plain `Package.swift` manifest missing from the archive top level, a versioned `Package@swift-*.swift` sitting next to it, a `resources`/`plugins` target argument, an implicit resource SwiftPM processes without `resources:` (`.xcassets`, `.xib`, `.nib`, `.storyboard`, `.xcstrings`, `.xcdatamodeld`, `.xcdatamodel`, `.xcmappingmodel`, `.metal`, `.xcprivacy`, or `.lproj` content) naming the package, the target and the resource path, a reached `executableTarget`/`binaryTarget`/`systemLibrary`/`plugin`/`macro` target, a missing target directory, sources reaching zero Swift files, a target mixing Swift and C-family sources naming the package and the target, or holding assembly sources naming the file (READMEs, licenses and DocC catalogs are skipped, as are `exclude:`/`sources:` entries naming nothing on disk), a `path:`, `sources:`, `exclude:`, `publicHeadersPath:` or `.headerSearchPath` that is absolute or leaves its base (SwiftPM drops empty and `.` segments and a trailing `/` first, so `.`, `./x`, `x/` and `""` stay inside the target), `#if`, string interpolation, variables, and unknown `Package`/product/target arguments. Every message names the package identity, `Package.swift`, and the line. A `swift_package_build_files` entry (`identity ->` label, resolved in the module that writes the `flutter.pub` tag) replaces the generated BUILD file with a hand-written one but still downloads the pinned archive, so the identity keeps needing its `swift_package_sha256` entry; it is the escape hatch for refused packages. The spoke's repository root is the package root: the archive's single top-level directory (`<Repo>-<revision>/`) is stripped, so an override BUILD file sees `Package.swift` and `Sources/...` at the root, whatever the pinned revision, and a pin bump never breaks it. For example, `swift_package_build_files = {"bigint": "//third_party:bigint.BUILD"}` with

```starlark
load("@rules_swift//swift:swift_library.bzl", "swift_library")

swift_library(
    name = "BigInt",
    srcs = glob(["Sources/**/*.swift"]),
    module_name = "BigInt",
    visibility = ["//visibility:public"],
)
```

in `//third_party:bigint.BUILD`.

### Apple plugin preprocessor defines (`apple_plugin_defines`)

A CocoaPods app adds preprocessor defines to one plugin's Apple code in its Podfile `post_install` (`GCC_PREPROCESSOR_DEFINITIONS`). `flutter.pub(apple_plugin_defines = ...)` is the Bazel analogue, keyed by the plugin's pub package name (the deprecated `ios_plugin_defines` alias keeps working in 1.x with a warning):

```starlark
flutter.pub(
    name = "deps",
    lock = "//:pubspec.lock",
    apple_plugin_defines = {
        "permission_handler_apple": [
            "PERMISSION_CAMERA=1",
            "PERMISSION_MICROPHONE",
        ],
    },
)
```

Every entry reaches that plugin's C-family compiles (a pure Objective-C plugin, and the ObjC half of a mixed plugin) as `-D<entry>` on both the iOS and macOS `flutter_apple_plugin_library` targets, and a plugin's defines reach every same-package local target its manifest reaches alongside its primary target. Only an entry without `=` (`NAME`) also reaches the Swift compile, as `-D<NAME>`: a Swift compilation condition carries no value, so `NAME=VALUE` adds no Swift flag rather than silently dropping the value. An entry whose name before the first `=` is not a C preprocessor name fails evaluation, as does a key naming no locked package or naming a Flutter SDK package (`integration_test`, `flutter_test`, ...); a key whose package has no Apple sources, or whose BUILD comes from an overlay, fails the spoke fetch because the defines would reach nothing.

Static `GCC_PREPROCESSOR_DEFINITIONS` from a plugin's `.podspec` (`pod_target_xcconfig` / `xcconfig`) are applied automatically and overridden per macro name by `apple_plugin_defines`; string-literal values such as `'LIBRARY_NAME="my-plugin"'` keep their C quotes in Objective-C compiles. Podspec values built with Ruby interpolation are skipped: pass those through `apple_plugin_defines`.

`permission_handler_apple` 9.6.4 reads these defines (from its `PermissionHandlerEnums.h`; the pub archive's SHA-256 is `b69e6b8300f9584af5ab81b41cdaa544e1b45e6fca0a30b0f9a9a120d90fc8a5`): `PERMISSION_APP_TRACKING_TRANSPARENCY`, `PERMISSION_ASSISTANT`, `PERMISSION_BLUETOOTH`, `PERMISSION_CAMERA`, `PERMISSION_CONTACTS`, `PERMISSION_CRITICAL_ALERTS`, `PERMISSION_EVENTS`, `PERMISSION_EVENTS_FULL_ACCESS`, `PERMISSION_LOCATION`, `PERMISSION_MEDIA_LIBRARY`, `PERMISSION_MICROPHONE`, `PERMISSION_NOTIFICATIONS`, `PERMISSION_PHOTOS`, `PERMISSION_PHOTOS_ADD_ONLY`, `PERMISSION_REMINDERS`, `PERMISSION_SENSORS`, `PERMISSION_SPEECH_RECOGNIZER`.

### Apple plugin native dependencies (`apple_plugin_deps`)

When a plugin's native Apple dependencies are computed by a program rather than a readable manifest, map the plugin's pub package name to one Bazel target holding every native dependency its Apple code needs (the deprecated `ios_plugin_deps` alias keeps working in 1.x with a warning):

```starlark
flutter.pub(
    name = "deps",
    lock = "//:pubspec.lock",
    apple_plugin_deps = {
        "google_sign_in_ios": "//third_party/google_sign_in:apple_deps",
    },
)
```

Labels resolve in the module that writes the tag. Each mapped plugin spoke receives only its own label, skips reading `<platform>/<pkg>/Package.swift`, `darwin/<pkg>/Package.swift`, `Package.resolved` and the hub's native-deps table, and links that target for every Apple platform where the plugin ships sources while still compiling the plugin's own sources. A key naming no locked package or a Flutter SDK package fails evaluation; a key whose package has no iOS or macOS Apple sources, or uses an overlay `BUILD`, fails the spoke fetch because the dependency would reach nothing.

### Regenerating pubspec.lock

Bazel reads `pubspec.lock` and never writes it. To regenerate it, use the Flutter toolchain the rules pin rather than a Flutter installed on your machine:

```sh
bazel run @rules_flutter//flutter:pub -- get       # after editing pubspec.yaml
bazel run @rules_flutter//flutter:pub -- upgrade
bazel run @rules_flutter//flutter:pub -- add qr
```

Arguments pass through to `dart pub` unchanged, and the command runs at your workspace root, so the lock lands where `flutter.pub` reads it. The same command creates the first lock: a `flutter.pub` lock of the root module that does not exist yet, or is empty, reads as a lock without packages, so its hub is empty and a build that uses it fails, naming the lock and this command.

The version of Flutter that resolves the lock matters, and a mismatch is easy to miss. Pub treats the running Dart and Flutter versions as constraints, so an older installation quietly picks older packages, and the lock it writes is still valid. For example, resolving `e2e/plugin_example` with Flutter 3.41.6 pins `meta 1.17.0`, while the pinned 3.44.1 toolchain pins `meta 1.18.0`. Nothing downstream can tell the difference.

The fetched toolchain contains engine artifacts and a Dart SDK but no `bin/flutter`, so this target runs `dart pub` with `FLUTTER_ROOT` pointed at a tree assembled from the same Flutter release. That tree is fetched the first time you run the target. Because it is `dart pub` rather than `flutter pub`, it writes `pubspec.lock` and `.dart_tool/package_config.json` and does not write `.flutter-plugins-dependencies`. rules_flutter generates the plugin registrants from the build graph and needs no such file for them, but the Android, CocoaPods and SwiftPM pins read it: run `flutter pub get` before you pin again.

A package below the workspace root, such as a `tools/*` package, is resolved by the same target with pub's `--directory` flag. The path is relative to the workspace root:

```sh
bazel run @rules_flutter//flutter:pub -- get --directory tools/my_tool
```

Commit `pubspec.yaml`, `pubspec.lock`, and `MODULE.bazel.lock` together. When an update bot such as Dependabot or Renovate edits `pubspec.lock` without running Bazel, see [`rules_dart`'s Update bots guide](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_dart/docs/pub.md#update-bots) to refresh `MODULE.bazel.lock`.

### Packages with build hooks

Some pub packages build native code through a Dart `hook/build.dart` (Dart Native Assets), and some ship a `hook/link.dart`. rules_flutter runs them as `flutter build` does, through the Dart SDK's own `package:hooks_runner`: one sandboxed, offline action per package and target platform, with the C toolchain Bazel resolves for that platform (the NDK's `clang` for Android). The libraries they report are bundled and named in the app's `NativeAssetsManifest.json`; nothing names them in a BUILD file. In release and profile builds, `hook/link.dart` runs for every package in `deps` that ships one (passing `linkingEnabled: true` to `hook/build.dart`), and the app bundles the link hook's resulting code and data assets (declare any emitted data assets in `link_hook_assets`).

Three attributes of `flutter.pub` widen what a hook may use, as `pub.from_lock` does in rules_dart (see rules_dart's `docs/pub.md`, "Build hooks"):

- `hooks: user_defines: <package>:` in the `pubspec.yaml` next to the lock reaches that one hook, so an unrelated pubspec edit reruns none;
- `hook_data` maps files outside a package that its hook reads (`{"@sqlite3//:sqlite3.c": "sqlite3"}`);
- `hook_network` lets one package's hook download, which Bazel then neither pins nor caches by content. Without it, a hook that downloads fails with a message naming the package and both ways out (on Windows, where Bazel cannot keep an action offline, only a hook that follows proxy settings).

An app on `drift` or `sqlite3` 3.x compiles SQLite from source: the `user_defines` and `bazel_dep` / `hook_data` lines are in rules_dart's `docs/pub.md`, "Migrating from `ignore_hooks` and the curated code assets", with `hook_data` on the `flutter.pub` tag.

On Android a hook builds for the API level of the build flag `--@rules_dart//dart:hook_android_api` (default 24, Flutter's default minSdk), which `flutter build` takes from the app's minSdk. An app whose minSdk is below 24 sets it in `.bazelrc`, not in `MODULE.bazel`: `build --@rules_dart//dart:hook_android_api=<minSdk>`. A hook library built for a higher API than the app's minSdk fails the Android build, naming the library (see [the NDK's API level](docs/android-model.md#the-ndks-c-toolchains-rules_android_ndk)).

`e2e/build_hooks` runs `sqlite3` from source, a path package whose hook compiles C, one with a link hook and one whose hook builds nothing, on Linux and Android. Overlays (`ext/` and `flutter.plugin_overlays(roots = [...])`) still replace a package's generated BUILD file where its Android code needs one; a hub consults the root module's roots first, then its own module's roots. On a Mac the hooks run for a `flutter_test` and for a macOS app, which carries their libraries in `Contents/Frameworks` under their file names, with the install name `@rpath/<file>`, built for the app's `minimum_os_version` and signed with the app (no attribute to set); two packages whose libraries share a file name fail the build, naming both. An iOS app (`flutter_ios_app`, simulator and device) runs build hooks and link hooks with the matching SDK (`iphonesimulator` or `iphoneos`) and carries each library as `Frameworks/<name>.framework/<name>`, with an Info.plist and the install name `@rpath/<name>.framework/<name>` (no attribute to set); a hook that builds nothing does not stop the build, and two libraries that would share a framework name fail it, naming both packages. A hand-written `ios_application` takes them from the `hook_frameworks` output group of its `flutter_ios_native_frameworks_gen` target and sets `hook_frameworks_embedded = True` there (see its docstring); until it does, a hook library fails the build, naming it. `sqlite3` and `webcrypto` still keep their Bazel replacements on macOS and iOS, and `objective_c` on iOS, until macOS parity is verified for all three ([#527](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/527)); on macOS objective_c's own hook builds its library (rules_dart's `docs/pub.md`, "Apple targets"). `e2e/build_hooks` builds `cupertino_http` 3.3.0 for a macOS app and an iOS simulator app and calls it in both. In `e2e/ffi_example` a path package's own hook (`native_sub`) builds a library on every OS, and the macOS app calls it. `e2e/macos_example`'s `:app_hooks` calls objective_c (its own hook) and sqlite3 (the replacement).

**Limits of 1.0.0.** Hooks that run other build programs, such as `./configure` and `make`, CMake or `cargo`: a hook's action has only the C toolchain on its `PATH`. `sodium`'s hook, which builds libsodium, stops Zulip's Android and iOS builds there. The way out today is an overlay with a library built by Bazel; [#667](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/667) adds the tools.

### Native code from Bazel

A Flutter app can depend on native code built by any Bazel rule that produces a shared library: `rules_cc`, `rules_rust`, and so on. List the library in `native_deps` and it is bundled beside the app, where `dart:ffi` can open it:

```starlark
cc_shared_library(
    name = "my_native_lib",
    deps = [":my_cc_lib"],
)

flutter_application(
    name = "my_app",
    package_name = "my_app",
    main = "lib/main.dart",
    native_deps = [":my_native_lib"],
    deps = ["@deps//:flutter"],
)
```

If you would rather bind with `@Native(assetId: ...)` and let the Dart VM find the library, declare it as a code asset with rules_dart's `dart_code_asset`, and list it in a `flutter_plugin`'s or `flutter_library`'s `code_assets`. `e2e/ffi_example` shows both styles side by side.

#### Native edits in the dev loop

A running process cannot pick up a rebuilt native library; it keeps the one it already loaded. After an edit to native code, run `flutter_dev run` again: it rebuilds the app, and the stock tool reinstalls and relaunches it.

On the web the same wrapper goes in `flutter_web_bundle`'s `native_modules`, which both serves the `.wasm` module and declares it. The situation is the same: the page instantiates the module once and a hot reload does not re-run `main()`. A web hot restart does re-run `main()`, so it re-fetches the module with no relaunch.

### Bazel modules

What a plain consumer's module graph pulls in, by feature. Floors are what `rules_flutter`'s own `MODULE.bazel` declares; higher versions resolve by MVS as usual, except where noted.

| Feature | Modules | Notes |
|---|---|---|
| Every app | `ai_rules_dart` 1.19.0 (repo_name `rules_dart`; the `Mivr` fork release, taken via `archive_override` above), `bazel_skylib`, `platforms`, `package_metadata` | Dart compilation, hooks, codegen. |
| iOS / macOS bundles | `rules_apple` ≥ 4.5.3, `rules_swift`, `apple_support`, `rules_cc` | 4.5.3 is the proven floor: `e2e/min_versions` pins it exactly and builds both Apple legs. `rules_swift`/`apple_support` float to the graph's maxima (4.5.3 accepts Swift at compatibility level 3). |
| Android (APK, bundle, AAR) | `rules_kotlin` ≥ 2.3.0, `rules_java` | The app's Android side is built from its pinned Gradle model with AGP's own tools, fetched by the hashes in the pin: no `rules_android`, no `rules_jvm_external`, no Maven lock file and no Go toolchain. `rules_kotlin` compiles the Kotlin of the app and its plugins on the standard library Gradle resolved; 2.3.0 is the oldest release whose compiler reads the Kotlin 2.4.0 of a Flutter 3.47 app, and each workspace declares the release it wants (`e2e/min_versions` builds on the floor). |
| Repository tools | Resolved inside `rules_flutter` | `rules_flutter_tool_deps` is the ruleset's own isolated `pub.from_lock` hub in rules_dart's `pub` extension, shipped with its plan, so a consumer makes no pub request for it and never names it. |
| No feature | No `rules_python` | The iOS screenshot/tunnel helpers are `dart_binary` drivers over a host `python3` (a documented host prerequisite like Xcode), so neither this repo's graph nor any consumer's contains `rules_python`. |

Dev-only and never evaluated by consumers: `rules_multitool`, `buildifier_prebuilt`, `bazelrc-preset.bzl`, `llvm` with its eight `@llvm//toolchain:*` registrations, and the root-only `single_version_override` pinning this repo's own builds to `rules_apple` 5.2.0. (The `go_sdk.download` pin, by contrast, is a regular dependency so every consumer's Android host tools use it; it only downloads when a Go toolchain resolves.)

## Building for each platform

Every platform has two levels of API:

- **A convenience macro** such as `flutter_macos_app`. It finds the runner files `flutter create` wrote, wires up every internal target, and is what most apps should use.
- **Composable rules** such as `flutter_macos_runner_lib_gen`, for when you need control over a piece the macro decides for you. Each platform section shows them in a collapsed block.

The macros take `flutter create` output as it is. You do not need to edit the generated `Runner` folders.

### Outputs

These tables are the public API of the app macros: the targets each one makes, what `bazel build` gives for each, and their output groups. Any other target a macro makes is internal: private and `manual`, so another package cannot name them and `bazel build //pkg:all` builds them only as a dependency. The mode is the one of [Build modes](#build-modes): `-c dbg` is debug (the kernel, run by the JIT), a plain build and `-c opt` are release (AOT), and the `profile` flag is profile. An Android app's mode is its `variant`, whatever `-c` is.

**`flutter_macos_app(name = "app")`**

| Target | What `bazel build` gives | Output groups |
|---|---|---|
| `:app` | `<app_name>.zip`, holding the `<app_name>.app` bundle. Debug: `App.framework` carries the kernel; profile and release: the AOT library. | Those of rules_apple's `macos_application`. |
| `:app_symbols` | Profile and release: the Dart symbols (`<application>.darwin-<arch>.symbols`) and obfuscation map (`<application>.darwin-<arch>.obfuscation_map.json`), when the application sets `split_debug_info` and `obfuscate`. Without `split_debug_info`, or in debug, building it fails in an action (`tags = ["manual"]`). | `debug_info` (the `.symbols` files), `obfuscation_map` |
| `:app_version` | The app's `AppleBundleVersionInfo` JSON (`app_version.apple_version.json`) for its extensions, when `version` is unset. | |

**`flutter_ios_app(name = "app")`**

| Target | What `bazel build` gives | Output groups |
|---|---|---|
| `:app` | `<app_name>.ipa` for a device; with the simulator's CPU, the simulator app (debug only). Debug: the kernel; profile and release: the AOT library. | Those of rules_apple's `ios_application` (`dsyms` includes Runner, `App.framework`, `Flutter.framework`, and dynamic/native frameworks when `--apple_generate_dsym` is set). |
| `:app_symbols` | Profile and release: the Dart symbols (`<application>.ios-<arch>.symbols`) and obfuscation map (`<application>.ios-<arch>.obfuscation_map.json`), when the application sets `split_debug_info` and `obfuscate`. Without `split_debug_info`, or in debug, building it fails in an action (`tags = ["manual"]`). | `debug_info` (the `.symbols` files), `obfuscation_map` |
| `:app_version` | The app's `AppleBundleVersionInfo` JSON (`app_version.apple_version.json`) for its extensions, when `version` is unset. | |

**`flutter_android_app(name = "app")`** (from the pin's `defs.bzl`)

| Target | What `bazel build` gives | Output groups |
|---|---|---|
| `:app` | Debug: split APKs (`app_base.apk`, one per Gradle project, the Dart payload), so that an edit rewrites only its own split. Profile and release: the one APK of `:app_apk`. | |
| `:app_apk` | Always one APK, the whole app, as `flutter build apk` gives (`app_apk-unsigned.apk` for a release signed outside the build). With `split_per_abi`, also `:app_apk_<abi>`, one APK per ABI. | |
| `:app_bundle` | The app bundle (`.aab`), as `flutter build appbundle` gives. | |
| `:app_symbols` | Profile and release: the Dart symbols, one `.symbols` file per ABI, and the obfuscation map, when the application sets `split_debug_info` and `obfuscate`. Debug: nothing. | `debug_info` (the `.symbols` files), `obfuscation_map` |
| `:app_install` | `bazel run` installs and starts the app on a device (in release/profile with an external key, signs with `android/key.properties`, `ANDROID_KEYSTORE_*`, or `-- --debug-key`, selects the matching ABI under `split_per_abi`, or installs from `.aab` via `-- --from-bundle`). | |
| `:app_mapping` | R8's mapping file, when the variant is minified. | |
| `:app_sign`, `:app_bundle_sign` | `bazel run` signs a release whose signing configuration is not the debug one, outside the build. | |
| `:app_crashlytics_upload` | `bazel run` uploads R8's mapping file and Dart `.symbols` files to Firebase Crashlytics for a release variant when the pin enables Crashlytics, outside the build. | |

iOS `.dSYM` bundles are emitted when `--apple_generate_dsym` is set (see [Symbols and crash reports](#symbols-and-crash-reports)).

**`flutter_linux_app(name = "app")`**

| Target | What `bazel build` gives | Output groups |
|---|---|---|
| `:app` | The directory `app/<app_name>/`, laid out as `flutter build linux` lays it out: the executable, the engine library, `lib/libapp.so` (profile and release), and `data/` with `flutter_assets` (with the kernel in debug) and `icudtl.dat`. | `debug_info`, `obfuscation_map` (forwarded from `application`) |
| `:app_symbols` | Profile and release: the Dart symbols (`<application>.linux-<arch>.symbols`) and obfuscation map (`<application>.linux-<arch>.obfuscation_map.json`), when the application sets `split_debug_info` and `obfuscate`. Without `split_debug_info`, or in debug, building it fails in an action (`tags = ["manual"]`). | `debug_info` (the `.symbols` file), `obfuscation_map` |

**`flutter_windows_app(name = "app")`**

| Target | What `bazel build` gives | Output groups |
|---|---|---|
| `:app` | The directory `app/<app_name>/`, laid out as `flutter build windows` lays it out: the executable, the engine library, `data/app.so` (profile and release), and `data/` with `flutter_assets` (with the kernel in debug) and `icudtl.dat`. | `debug_info`, `obfuscation_map` (forwarded from `application`) |
| `:app_symbols` | Profile and release: the Dart symbols (`<application>.windows-<arch>.symbols`) and obfuscation map (`<application>.windows-<arch>.obfuscation_map.json`), when the application sets `split_debug_info` and `obfuscate`. Without `split_debug_info`, or in debug, building it fails in an action (`tags = ["manual"]`). | `debug_info` (the `.symbols` file), `obfuscation_map` |

On Windows, Dart AOT code (`data/app.so`) is an ELF library whose split debug info is a `.symbols` file (matching stock `flutter build windows --split-debug-info`), while native C++ symbols for `<app_name>.exe` are PDB (`.pdb`) files in stock MSVC builds (non-`dbg` runner builds here omit PDBs).

**`flutter_web_app(name = "app")`**

| Target | What `bazel build` gives | Output groups |
|---|---|---|
| `:app` | The directory `app_web/` to serve: `index.html`, `flutter_bootstrap.js`, the dart2wasm module and its dart2js fallback (none in a debug build, see `js_fallback`) | `dump_info` (dart2js's `--dump-info` JSON when `dump_info = True`, else empty) |

### macOS

Requires Xcode. Run `flutter create --platforms=macos .` first so `macos/Runner/` exists.

```starlark
load("@rules_flutter//flutter:macos.bzl", "flutter_macos_app")

flutter_macos_app(
    name = "my_app_macos",
    application = ":my_app",
    bundle_id = "com.example.myapp",
    app_name = "My App",
)
```

| Attribute | Description |
|---|---|
| `application` | A `flutter_application` target. Required. |
| `bundle_id` | The macOS bundle identifier. Required. |
| `app_name` | Display name for the menu bar and window title. Defaults to the target name. |
| `minimum_os_version` | Defaults to `"12.0"`, which is what the prebuilt engine is built for. A lower value is refused rather than warned about. |
| `info_plist` | Replaces the discovered `macos/Runner/Info.plist`. |
| `info_plist_values` | Map of `$(VAR)` / `${VAR}` placeholder names to replacement strings applied to `Info.plist` and entitlements files. Values are XML-escaped and cannot reference other `$(...)` variables. Accepts `select()`. |
| `info_plist_value_files` | Map of placeholder names to single-file labels whose contents provide the replacement strings (read inside the build action so contents never appear on the command line). Embedded in the built app and remote cache, so not true secrets. |
| `development_language` | Replacement for `$(DEVELOPMENT_LANGUAGE)` in `Info.plist`. Defaults to `"en"`. |
| `version` | The bundle's version target (`AppleBundleVersionInfo`, such as an `apple_bundle_version`). Defaults to `<name>_version`, which takes the application's version as `flutter build` does: `version: 1.2.3+4` gives `CFBundleShortVersionString` 1.2.3 and `CFBundleVersion` 4. Pass it to the app's extensions too. See [App version](#app-version). |
| `entitlements` | Replaces the entitlements wiring. By default the macro finds `macos/Runner/DebugProfile.entitlements` and `Release.entitlements` and picks one by compilation mode. |
| `additional_entitlements` | Entitlement plist files merged into the selected base in every compilation mode. See [Release builds and permissions](#release-builds-and-permissions). |
| `app_icons` | Defaults to the `AppIcon.appiconset` in `macos/Runner/Assets.xcassets`. The other sets of the catalog are compiled whatever it says. See [App icons](#app-icons). |
| `accent_color` | The name of a colour set in the catalog to use as the accent colour (`NSAccentColorName`). See [App icons](#app-icons). |
| `runner_resources` | The Runner files Xcode copies besides code and the catalog. Default: discover translated texts, `PrivacyInfo.xcprivacy` and `GoogleService-Info.plist` in `macos/Runner`. A list takes exactly those files; `[]` takes none. See [Runner files](#runner-files). |
| `runner_deps` | `swift_library` targets linked into the runner. See [App Intents](#app-intents). |
| `runner_provided_plugins` | Pub package names of plugins whose native code the runner provides itself, in `runner_deps`. Their Apple plugin libraries from the pub hub are neither built nor linked; the registrant still registers them. See [Plugins the runner provides](#plugins-the-runner-provides). |
| `exclude_plugins` | Implementing package names to leave out of the app: their native macOS libraries are neither compiled, nor linked, nor registered. See [iOS plugin registrant](#ios-plugin-registrant). |

The output is a `.zip` holding the `.app` bundle, which contains `FlutterMacOS.framework`, `App.framework`, and `flutter_assets/` (see [Outputs](#outputs)). To unpack it into `build/macos/Build/Products/Release/<App>.app` for packaging scripts, add `flutter_desktop_export(name = "export_macos", app = ":my_app_macos")` and run `bazel run -c opt //:export_macos` (see [Exporting and packaging desktop apps](docs/desktop-packaging.md)). To run the app directly on a Mac, pass CLI flags with `bazel run //:my_app -- --some-app-argument` (the rule's `args` attribute works automatically; for hot reload, use `flutter_dev` in [The dev loop](#the-dev-loop)). For Developer ID signing with the Hardened Runtime for distribution outside the Mac App Store, see [Releasing a macOS app](docs/macos-release.md).

One build makes the app for one CPU type, the one of the Mac that builds it. `flutter build macos --release` makes a universal app; these rules do not. `--macos_cpus` with two CPU types (`arm64,x86_64`) fails at analysis, because `App.framework` would hold the Dart code for one of them only and the app would not start on the other Mac. For an Intel app, build on an Intel Mac; for Apple silicon, on an Apple silicon Mac.

`--macos_cpus` with one CPU type that is not the building Mac's (`x86_64` on an Apple silicon Mac) fails at analysis with Bazel's own error on the `flutter_application`: `While resolving toolchains for target //:app_flutter: No matching toolchains found for types: @@ai_rules_flutter+//flutter:toolchain_type`. It means that no Flutter SDK of this build compiles Dart code for that CPU type on the Mac that runs the tools. Build the app on a Mac of that CPU type, or register an execution platform of one (`--extra_execution_platforms=@rules_flutter//flutter/platforms:macos_x64` with remote execution on an Intel Mac).

#### Faster rebuilds after a Dart edit (opt-in)

After a Dart edit of a debug app, most of the rebuild is packaging, not compiling: rules_apple zips the bundle (`BundleApp`), then unzips, signs and zips it again (`ProcessAndSign`). Its tree-artifact outputs bundle and sign in one action and leave a `.app` directory in place of the `.zip`. Turn them on for the debug loop only, with a config of its own:

```
# .bazelrc
build:apple_dev --@rules_apple//apple/build_settings:use_tree_artifacts_outputs=true
```

```sh
bazel build --config=apple_dev //:my_app_macos
```

On `e2e/hello_world` (a 107 MB debug app, a hosted `macos-26` runner with 3 CPUs), the build after one Dart edit took 2.91 s instead of 5.10 s (median of 10 alternating pairs, faster in all 10); the two apps hold the same files and links, and `codesign --verify --deep --strict` accepts both. A release build (`-c opt`) saves about the same 1.5 to 2 s of packaging, a smaller share of its time.

The flag is one for the whole build: with it, no Apple app of that build writes its `.zip`, and Bazel leaves the `.app` read-only. A test or script that reads the `.zip` needs the default, so keep the config out of CI. `bazel cquery --config=apple_dev --output=files //:my_app_macos` names the `.app`; `flutter_dev run` takes it as it takes the `.zip`. For the iOS simulator, [the iOS example](e2e/ios_example/README.md#faster-rebuilds-after-a-dart-edit-opt-in) shows the same flag with `simctl install`.

<details>
<summary>Composable rules</summary>

```starlark
load("@rules_flutter//flutter:macos.bzl",
    "flutter_entitlements_merge",
    "flutter_macos_engine",
    "flutter_macos_framework_gen",
    "flutter_macos_info_plist_gen",
    "flutter_macos_menu_xib_gen",
    "flutter_macos_native_libs_gen",
    "flutter_macos_registrant_gen",
    "flutter_macos_runner_lib_gen")

flutter_macos_framework_gen(name = "my_framework", application = ":my_app")
flutter_macos_registrant_gen(name = "my_registrant", application = ":my_app")
flutter_macos_engine(name = "my_engine")
flutter_macos_native_libs_gen(name = "my_native_libs", application = ":my_app")
flutter_macos_info_plist_gen(name = "my_info_plist", app_name = "My App")
flutter_macos_menu_xib_gen(name = "my_menu_xib", app_name = "My App")

flutter_macos_runner_lib_gen(
    name = "my_runner",
    registrant = ":my_registrant",
    engine = ":my_engine",
)

# rules_apple's `entitlements` takes one file. This merges additions into it.
# Additions only; a key present in both with different values is an error.
# Also exported from flutter:ios.bzl.
flutter_entitlements_merge(
    name = "my_entitlements",
    base = "macos/Runner/Release.entitlements",
    additions = ["entitlements/Network.entitlements"],
)

macos_application(
    name = "my_macos_app",
    bundle_id = "com.example.myapp",
    additional_contents = {
        ":my_framework": "Frameworks",
        ":my_native_libs": "Frameworks",
    },
    infoplists = [":my_info_plist"],
    resources = [":my_menu_xib"],
    deps = [":my_runner"],
)
```

`flutter_macos_framework_gen` keeps the debug kernel inside `App.framework.zip`, so every Dart
edit rebuilds the zip. `flutter_macos_app` leaves it out and bundles it on its own. To do the
same, pass `split_debug_kernel = True` and add a `flutter_macos_kernel_blob_gen` target:

```starlark
flutter_macos_framework_gen(name = "my_framework", application = ":my_app", split_debug_kernel = True)
flutter_macos_kernel_blob_gen(name = "my_kernel_blob", application = ":my_app")

macos_application(
    # ...
    additional_contents = {
        ":my_framework": "Frameworks",
        ":my_kernel_blob": "Frameworks/App.framework/Versions/A/Resources/flutter_assets",
        ":my_native_libs": "Frameworks",
    },
)
```

</details>

#### macOS plugins with Swift Package Manager

macOS plugins that ship a `Package.swift` (under `macos/<name>` or `darwin/<name>`) can be pinned
into `swiftpm_model_macos.json` and built without running SwiftPM at build time, alongside an app's
iOS `swiftpm_model.json`:

```starlark
# BUILD.bazel
load("@rules_flutter//flutter:macos.bzl", "flutter_macos_app", "flutter_swiftpm_pin")

flutter_swiftpm_pin(
    name = "swiftpm_pin_macos",
    platform = "macos",
)
```

```starlark
# MODULE.bazel
flutter.swiftpm_model(model = "//:swiftpm_model_macos.json")
flutter.pub(
    name = "deps",
    lock = "//:pubspec.lock",
    swiftpm_model_macos = "//:swiftpm_model_macos.json",
)
```

Run `bazel run //:swiftpm_pin_macos` on macOS with Xcode to write `swiftpm_model_macos.json`, and
`bazel run //:swiftpm_pin_macos -- --check` (including on Linux without Swift) to verify it matches
`pubspec.lock`, `macos/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved`, and each plugin's
manifests. A package pinned at the same version in both `swiftpm_model` and `swiftpm_model_macos`
is fetched once; binary targets select `macos-arm64_x86_64` and dynamic frameworks are embedded
under `Contents/Frameworks` with version links and signatures. SwiftPM package and plugin (`own`) resource
bundles use macOS layout (`Contents/Info.plist`, `Contents/Resources/`) and land under
`Contents/Resources` of the `.app`, while the app's build stops at a podspec-only plugin that imports another
pod, unless you supply it (`#693`, [plugin support](docs/plugin-support.md#macos)).
See [docs/swiftpm-user-guide.md](docs/swiftpm-user-guide.md#macos-plugins).

### iOS

To keep builds (or an agent that builds) away from the rest of your Mac, build debug apps for the simulator, Android, macOS and the web in a container, with no change to the project: [`docs/flutter-container.md`](docs/flutter-container.md).

Requires Xcode. Run `flutter create --platforms=ios .` first so `ios/Runner/` exists, and add `flutter_ios_engine` to `use_repo`. Moving an existing Xcode project? See [Migrating an iOS or macOS Xcode project](docs/migrate-ios.md) for where each Xcode setting, flavor, capability, and resource goes in `flutter_ios_app` and `flutter_macos_app`.

Plugins whose iOS code needs other native packages get them from a pinned model, the way stock Flutter gets them from CocoaPods or SwiftPM. Pick by what your app's pubspec turns on:

| Your app | Use |
|---|---|
| no plugin needs another pod or a remote Swift package | nothing |
| CocoaPods (SwiftPM off in the pubspec) | `apple_model.pin`: `bazel run //:apple_pin` ([the pin](docs/apple-model.md), [the build](docs/ios-pods-from-model.md)) |
| SwiftPM (Flutter's default since 3.44) | `swiftpm_model`: `bazel run //:swiftpm_pin`, then `flutter.pub(swiftpm_model = "//:swiftpm_model.json")` ([guide](docs/swiftpm-user-guide.md)) |
| SwiftPM, with plugins that have only a podspec that needs pods | both models on one hub, as stock mixed mode ([steps](docs/swiftpm-user-guide.md#an-app-in-the-middle-of-the-move)) |

Each model on its own is stable and supported on iOS for all of 1.x (including targeted feature additions to `apple_model.pin`), and neither is recommended over the other (`apple_model` is exported from `@rules_flutter//flutter:extensions.bzl`, and the legacy `@rules_flutter//flutter:ios.bzl` path still works); using both models together on one hub (hybrid iOS / mixed mode) is stable too ([support policy](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/SUPPORT.md)). `apple_model` is iOS only — macOS hybrid is unsupported; see [CocoaPods model limits](docs/ios-pods-from-model.md#limits). For Flutter 3.44 (`3.44.8`), iOS builds are supported with `apple_model.pin` (CocoaPods) only for now; `swiftpm_model` is tested on Flutter 3.47 and 3.50 ([support policy](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/SUPPORT.md)). A plugin whose native dependencies a program computes maps them by hand with [`apple_plugin_deps`](#apple-plugin-native-dependencies-apple_plugin_deps). The older reader of `Package.resolved` (`swift_package_resolved`) is [deprecated](#ios-native-swiftpm-dependencies), and the `Podfile.lock` reader was removed in 1.0.0: see [Upgrading](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/upgrading.md).

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_ios_app")

flutter_ios_app(
    name = "my_app_ios",
    application = ":my_app",
    bundle_id = "com.example.myapp",
)
```

| Attribute | Description |
|---|---|
| `application` | A `flutter_application` target. Required. The app's flavor comes from this target (`flavor = "prod"`): `flutter_ios_app` has no `flavor` attribute, so declare one `flutter_application` and one `flutter_ios_app` per flavor; there is no second way to set the flavor. |
| `bundle_id` | The iOS bundle identifier. Required. |
| `families` | Device families. Defaults to `["iphone", "ipad"]`, as `flutter create` (`TARGETED_DEVICE_FAMILY = "1,2"`). `["iphone"]` builds an iPhone-only app, which runs in a small window on iPadOS; the App Store does not let an app that supported iPad drop it in an update. `flutter create`'s icon set works for iPad as it is (see [App icons](#app-icons)). |
| `app_name` | Display name. Defaults to the target name. |
| `minimum_os_version` | Defaults to `"15.0"`, which is what the prebuilt engine is built for. A lower value is refused rather than warned about. |
| `info_plist` | Replaces the discovered `ios/Runner/Info.plist`. |
| `info_plist_values` | Map of `$(VAR)` / `${VAR}` placeholder names to replacement strings applied to `Info.plist` and entitlements files. Values are XML-escaped and cannot reference other `$(...)` variables. Accepts `select()`. |
| `info_plist_value_files` | Map of placeholder names to single-file labels whose contents provide the replacement strings (read inside the build action so contents never appear on the command line). Embedded in the built app and remote cache, so not true secrets. |
| `development_language` | Replacement for `$(DEVELOPMENT_LANGUAGE)` in `Info.plist`. Defaults to `"en"`. |
| `version` | The bundle's version target (`AppleBundleVersionInfo`, such as an `apple_bundle_version`). Defaults to `<name>_version`, which takes the application's version as `flutter build` does: `version: 1.2.3+4` gives `CFBundleShortVersionString` 1.2.3 and `CFBundleVersion` 4. Pass it to the app's extensions too. See [App version](#app-version). |
| `launch_storyboard` | Replaces the launch storyboard. |
| `entitlements` | Replaces the entitlements wiring. By default the macro uses `ios/Runner/Runner.entitlements` if it exists. An app with no entitlements file is fine. |
| `additional_entitlements` | Entitlement plist files merged into the base in every compilation mode. Works even when the app has no entitlements file. See [Release builds and permissions](#release-builds-and-permissions). |
| `provisioning_profile` | A `.mobileprovision` file, usually a `local_provisioning_profile` target. Required for device builds, unused by simulator builds. See [Running on an iOS device](#running-on-an-ios-device). |
| `signing` | Whether to code sign the bundle. Defaults to `True`. A device build always needs a `provisioning_profile`, so `False` is refused at analysis. See [Unsigned device builds](#unsigned-device-builds). Separately, on `rules_apple` a debug simulator bundle skips code signing by default (`apple.skip_codesign_simulator_bundles`); `features = ["-apple.skip_codesign_simulator_bundles"]` signs it as before, and device and `-c opt` builds are unaffected. |
| `app_icons` | Defaults to the `AppIcon.appiconset` in `ios/Runner/Assets.xcassets`. The other sets of the catalog (the launch image, images, colours) are compiled whatever it says. See [App icons](#app-icons). |
| `accent_color` | The name of a colour set in the catalog to use as the accent colour (`NSAccentColorName`). See [App icons](#app-icons). |
| `runner_resources` | The Runner files Xcode copies besides code and the catalog. Default: discover translated texts, `PrivacyInfo.xcprivacy` and `GoogleService-Info.plist` in `ios/Runner`. A list takes exactly those files; `[]` takes none. See [Runner files](#runner-files). |
| `runner_deps` | `swift_library` targets linked into the runner. See [App Intents](#app-intents). |
| `runner_provided_plugins` | Pub package names of plugins whose native code the runner provides itself, from its own CocoaPods for example. Their Apple plugin libraries from the pub hub are neither built nor linked; the registrant still registers them. See [Plugins the runner provides](#plugins-the-runner-provides). |
| `exclude_plugins` | Implementing package names left out of the app: their native libraries are neither compiled, nor linked, nor registered. Also supported on `flutter_macos_app`, `flutter_linux_app`, and `flutter_windows_app`; Android always registers every collected native plugin. See [iOS plugin registrant](#ios-plugin-registrant). |
| `generated_registrant` | Whether the macro generates the Swift plugin registrant and wires it into the app. Defaults to `True`. `False` defines no registrant target and leaves the app's own registrant, listed in `additional_deps`, to register the plugins. See [iOS plugin registrant](#ios-plugin-registrant). |
| `swift_copts` | Extra flags for the runner's `swift_library`, appended after the flags the macro sets itself. See [iOS plugin registrant](#ios-plugin-registrant). |
| `additional_deps` | Labels appended to the final bundle's `deps`, after the runner, `App.framework` and the native frameworks, so a library that implements the app's own registrant is linked into the app. Not added to the runner; `runner_deps` does that. See [iOS plugin registrant](#ios-plugin-registrant). |

`rules_apple`'s `ios_application` handles the transition to iOS arm64. Without a SwiftPM resource bundle model, each plugin's `PrivacyInfo.xcprivacy` is packaged in its own `<plugin>_privacy.bundle` (or its podspec `resource_bundles` name) alongside a minimal `Info.plist` (`CFBundlePackageType = BNDL`) on both iOS and macOS, leaving the app's root `PrivacyInfo.xcprivacy` untouched.

<details>
<summary>Composable rules</summary>

```starlark
load("@rules_flutter//flutter:ios.bzl",
    "flutter_entitlements_merge",
    "flutter_ios_engine",
    "flutter_ios_framework_gen",
    "flutter_ios_info_plist_gen",
    "flutter_ios_native_frameworks_gen",
    "flutter_ios_registrant_gen",
    "flutter_ios_runner_lib_gen")

flutter_ios_framework_gen(name = "my_framework", application = ":my_app")
flutter_ios_registrant_gen(name = "my_registrant", application = ":my_app")
flutter_ios_engine(name = "my_engine")
flutter_ios_info_plist_gen(name = "my_info_plist", app_name = "My App")

# Frameworks for the app's Native Assets and `native_deps` libraries. If you
# leave this out of `deps` below, the app builds and renders normally and
# then fails every native call at runtime.
flutter_ios_native_frameworks_gen(name = "my_native_frameworks", application = ":my_app")

flutter_ios_runner_lib_gen(
    name = "my_runner",
    registrant = ":my_registrant",
    engine = ":my_engine",
)

ios_application(
    name = "my_ios_app",
    bundle_id = "com.example.myapp",
    families = ["iphone"],
    minimum_os_version = "15.0",
    deps = [":my_framework", ":my_native_frameworks", ":my_runner"],
)
```

`flutter_ios_framework_gen` keeps `flutter_assets` inside `App.framework` in
every build. A debug build that assembles its own bundle can leave the assets
out of the framework, so rules_apple's imported-framework processor does not
re-copy the kernel on every Dart edit. Call the `flutter_ios_framework` rule
directly with `split_debug_assets = True`, take its `flutter_assets` output
group, and add the files to the app root with an `apple_resource_group`:

```starlark
load("@rules_apple//apple:resources.bzl", "apple_resource_group")
load("@rules_flutter//flutter:ios.bzl", "flutter_ios_framework")

flutter_ios_framework(
    name = "my_framework_split",
    application = ":my_app",
    split_debug_assets = True,
)

filegroup(
    name = "my_split_assets",
    srcs = [":my_framework_split"],
    output_group = "flutter_assets",
)

apple_resource_group(
    name = "my_split_assets_group",
    structured_resources = [":my_split_assets"],
    strip_structured_resources_prefixes = ["my_framework_split/App.framework"],
)

ios_application(
    name = "my_ios_app",
    resources = [":my_split_assets_group"],
    # ...plus the deps shown above.
)
```

A debug app then has `Runner.app/flutter_assets/...` at its root. An AOT
(release or profile) build ignores the request: its assets stay inside
`App.framework` and the output group is empty.

</details>

#### Add-to-app xcframeworks

Experimental (see the [API stability policy](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/API-STABILITY.md)).
`flutter_ios_xcframeworks` produces the xcframework set Flutter's add-to-app
docs ask an existing Xcode project to link, without building an
`ios_application` with Bazel:

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_ios_xcframeworks")

flutter_application(
    name = "my_app",
    main = "lib/main.dart",
    deps = ["@deps//:flutter"],
)

flutter_ios_xcframeworks(
    name = "my_app_xcframeworks",
    application = ":my_app",
)
```

The target's files are four kinds of xcframework:

- **`App.xcframework`** has exactly two slices: `ios-arm64/App.framework` for a
  device and `ios-arm64_x86_64-simulator/App.framework` for the simulator.
  Both carry an AOT snapshot; the simulator slice is universal arm64 +
  x86_64.
- **`Flutter.xcframework`** is the pinned release engine, whatever `-c` and
  `--@rules_flutter//flutter:profile` say: the set is always a release build.
  Its files are links to that engine, not copies.
- **`FlutterPluginRegistrant.xcframework`** links the application's generated
  `GeneratedPluginRegistrant.swift`.
- **One `<Plugin>.xcframework` per native iOS plugin** in the application's
  transitive graph.

The layout and every `Info.plist` are written by the rule, so no
`xcodebuild -create-xcframework` runs. Drag the directories into the Xcode
target's "Frameworks, Libraries, and Embedded Content" and set them to
"Embed & Sign". The target is `manual` and macOS-only by default because the
AOT slices need a Darwin host.

See [Add-to-app iOS xcframeworks](docs/ios-add-to-app.md) for the full
attribute reference, the slice layout and the e2e proof.

#### Running on an iOS device

Simulator builds need no code signing, and a debug simulator bundle is not code signed by default: `flutter_ios_app` enables rules_apple's `apple.skip_codesign_simulator_bundles` there, which saves about 3 s of `ProcessAndSign` per edit. Device builds and `-c opt` builds are signed as before. To sign a debug simulator bundle, pass `features = ["-apple.skip_codesign_simulator_bundles"]`. Device builds need a provisioning profile, which is per-developer and should stay out of version control. `flutter_ios_app` takes it directly:

```starlark
# In a git-ignored //device package, so the credential stays local.
load("@rules_apple//apple:apple.bzl", "local_provisioning_profile")

local_provisioning_profile(
    name = "profile",
    profile_name = "iOS Team Provisioning Profile: *",
    tags = ["manual"],
)
```

```starlark
flutter_ios_app(
    name = "my_app_ios_device",
    application = ":my_app",
    bundle_id = "com.example.myapp",
    provisioning_profile = "//device:profile",
)

# For flutter_dev: the app above, always in debug mode and for a device. `manual` by default, too.
flutter_ios_device_debug_app(
    name = "my_app_iphone",
    app = ":my_app_ios_device",
)
```

The profile is the only difference from the simulator target, unless the app ships entitlements its profile cannot grant — see below. `flutter_ios_app` is tagged `manual` by default, so `bazel build //...` on a fresh clone does not try to load the missing `//device` package.

Keep the app target in the committed BUILD file and put only the `local_provisioning_profile` in `//device`. The profile is the one genuinely per-developer fact. If the whole device app lives in a git-ignored package it is invisible to review and CI, and it drifts. Two of this repository's own examples once had a device app that had quietly diverged from its committed simulator twin. The same advice applies if you assemble the app from the composable rules: give the device `ios_application` the same `deps` as the simulator one.

Then run it:

```sh
bazel run @rules_flutter//tools/flutter_dev -- run --bazel-target=//:my_app_iphone -d <device id>
```

`flutter_ios_device_debug_app` (experimental, see the [API stability policy](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/API-STABILITY.md)) sets the mode and the CPU for the app alone. The command line names neither, so Bazel keeps its analysis when you run tests and the app on an iPhone in turn. If you give it `tags`, keep `"manual"` among them: `bazel build //...` on a Mac would build the app's native code once more, and CI would need the profile.

A debug app starts only from a tool, so nothing ships this target: its output is no `.ipa`, and an archive, a symbol upload and the store check refuse it. For a debug `.ipa`, to install it with Xcode for example, build the app itself: `bazel build -c dbg --ios_multi_cpus=arm64 //:my_app_ios_device`.

So far this is tested on a Mac without a signature. Not tested yet: a signed app, a real iPhone, and hot reload there.

Without that target, name the CPU for `flutter_dev`: `--bazel-target=//:my_app_ios_device --bazel-arg=--ios_multi_cpus=arm64`. Without the option `rules_apple` builds for the simulator, also from a target with a `provisioning_profile`, and the result does not install on an iPhone or iPad.

Each iOS example ships a `device.example/` folder. Copy it to a git-ignored `device/` and set your bundle id.

**Finding the profile's name.** `profile_name` matches the profile's `Name` field, and that is not always `iOS Team Provisioning Profile: <bundle id>`. Xcode mints a per-bundle-id profile only for an App ID registered in the developer portal. For an unregistered id, which most example and scratch apps have, automatic signing issues the team wildcard profile, `iOS Team Provisioning Profile: *`, and that is what covers your bundle id. List what you have:

```sh
for f in ~/Library/Developer/Xcode/UserData/Provisioning\ Profiles/*.mobileprovision; do
  security cms -D -i "$f" | plutil -extract Name raw -
done
```

Without `provisioning_profile`, and with `signing` left on, a device build fails at analysis with "The provisioning_profile attribute must be set for device builds on this platform (ios)".

**Entitlements your profile cannot grant.** A simulator build is ad-hoc signed and validates nothing. A device build is signed against the profile, and an entitlement the profile does not grant fails it:

```
Target "//:my_app_ios_device" uses entitlements with the "aps-environment" key,
but the profile does not have this key
```

`aps-environment` is the common one. Xcode writes it into `ios/Runner/Runner.entitlements` the moment Push Notifications is enabled, it stays there long after the code that used it is gone, and a team wildcard profile can never grant it — push requires a registered App ID. The message names the profile, so the file is the last place you look, and `flutter_ios_app` discovers it silently because it is on disk. Pass `entitlements = False` on the device target to ship none:

```starlark
flutter_ios_app(
    name = "my_app_ios_device",
    application = ":my_app",
    bundle_id = "com.example.myapp",
    entitlements = False,
    provisioning_profile = "//device:profile",
)
```

Deleting the file is the wrong fix. It is the app's real answer for the profile that *does* grant push, and Xcode will write it again.

#### Unsigned device builds

`rules_apple` builds a device app only with a `provisioning_profile`: its device
pipeline adds a provisioning-profile step to every build, and no feature turns
that step off. `signing = False` therefore fails at analysis, with an error
naming the target and saying that rules_apple requires a
`provisioning_profile` for every device build. The rules have no unsigned
device bundle, the shape `flutter build ios --no-codesign` produces: the
`xtool` backend that built one was removed in 1.0.0 (see
[docs/upgrading.md](../docs/upgrading.md)). Running on a device needs the
signed target above.

**Getting a profile.** This is an Apple Developer account operation, and the rules cannot do it for you. You need a development profile whose App ID matches your `bundle_id`, installed under `~/Library/Developer/Xcode/UserData/Provisioning Profiles/`. Either create the App ID and a profile in the developer portal, download it, and double-click it, or let Xcode do it from any project with the right bundle id and automatic signing:

```sh
xcodebuild -project <some>.xcodeproj -scheme <scheme> -configuration Debug \
  -destination generic/platform=iOS \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration build
```

The project can be a scratch project. It does not need to be the app you build with Bazel, which has no `.xcodeproj` at all. Free "Personal Team" profiles expire after about seven days. When a build fails with "no provisioning profile was found named …", mint a fresh one.

For headless macOS CI signing (temporary keychains, `.p12` certificates, `fastlane match`, and API key profile downloads), see [iOS signing on a CI machine](docs/ios-signing-ci.md).

#### Checking an iOS release build

There is no way to run a release iOS build without a signing credential. That matters because release-only problems, such as [missing permissions](#release-builds-and-permissions), show up when you run the app, not when you read the code.

- **Device, `-c opt`.** The real thing. Needs a provisioning profile.
- **Simulator, `-c opt`.** Refused at analysis: "The iOS simulator runs debug builds only". The simulator engine runs kernel under the JIT and cannot load an AOT snapshot, so such a bundle would install, launch, and show a blank white screen with only `Engine run configuration was invalid` in the system log. `flutter build ios --simulator --release` refuses it too.

Use a debug build on the simulator and a device for release. A build for a device without `-c` is refused too: say `-c dbg` or `-c opt`. A test that needs a simulator bundle whatever `-c` says gets one from `flutter_ios_simulator_build`, which builds its `targets` with `-c dbg` whatever the command line says. Name it in a test's `data`, or use `flutter_ios_simulator_build_test` in place of a `build_test`:

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_ios_simulator_build_test")

flutter_ios_simulator_build_test(
    name = "ios_app_build_test",
    targets = [":app_ios"],
)
```

#### Checking an iOS app for the App Store

Add `flutter_ios_store_check_test` beside your iOS app target to catch common App Store submission mistakes before uploading — template `AppIcon.appiconset` icons, template `LaunchImage.imageset` splash images, wrong icon pixel dimensions, a `com.example` bundle identifier, or missing `CFBundleDisplayName` / `CFBundleShortVersionString` / `CFBundleVersion` / `MinimumOSVersion` keys:

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_ios_store_check_test")

flutter_ios_store_check_test(
    name = "store_check",
    app = ":app_ios",
    allow = ["launch_image"],  # waive individual checks if needed
)
```

The rule builds `app` in the caller's configuration without forcing a device build, so it runs on simulator builds with no signing identity. Valid `allow` entries: `app_icon`, `bundle_id`, `display_name`, `icon_size`, `launch_image`, `minimum_os_version`, `version`.

#### Symbols and crash reports

Build with `--apple_generate_dsym` to emit `.dSYM` bundles alongside a release (or profile) iOS app for crash symbolication with `atos` or Crashlytics:

```sh
bazel build -c opt --ios_multi_cpus=arm64 --apple_generate_dsym \
  --output_groups=+dsyms //:my_app_ios
```

This emits `.dSYM` bundles for the runner executable, `App.framework`, `Flutter.framework`, dynamic plugin frameworks, and `native_deps` / `code_assets` native frameworks (`flutter_ios_native_frameworks`, skipping binaries matched by `allow_non_macho`), and propagates them through `AppleDsymBundleInfo` into `rules_apple` `xcarchive` targets (`dSYMs/`). Under `--apple_generate_dsym`, `gen_snapshot` writes DWARF into an intermediate Mach-O object (`--macho-object`), `xcrun dsymutil` produces `App.framework.dSYM`, and `App.framework/App` is stripped afterward (removing locals, stabs, and any `__DWARF` segment, including under `obfuscate = True`) so shipped binaries keep matching UUIDs with no extra local or stab symbols. Without `--apple_generate_dsym`, no `dsymutil` actions run.

To [decode Dart stack traces](docs/crash-symbols.md#decode-a-stack-trace-by-hand), `split_debug_info = True` on `flutter_application` also emits the `.symbols` file exposed by `:my_app_ios_symbols` (and `:my_app_macos_symbols`, `:my_app_linux_symbols`, `:my_app_windows_symbols` for macOS, Linux, and Windows; output groups `debug_info` and `obfuscation_map`). See [Crash symbols for Crashlytics and Sentry](docs/crash-symbols.md).

For distribution signing, packaging an `.xcarchive`, and uploading to TestFlight or App Store Connect, see [Releasing an iOS app to TestFlight and the App Store](docs/ios-release.md), [Release pipelines](docs/release-pipelines.md), and [iOS signing on a CI machine](docs/ios-signing-ci.md) for headless macOS keychains, `.p12` certificates, `fastlane match`, and CI signing errors.

#### iOS plugin registrant

By default the registrant is `GeneratedPluginRegistrant.swift`: the runner is Swift and calls it directly. Apps whose runner is Objective-C (`AppDelegate.m`) need the Objective-C registrant instead, which is a composable-rules build: `language = "objc"` on `flutter_ios_registrant_gen` emits `GeneratedPluginRegistrant.h` and `GeneratedPluginRegistrant.m` matching the flutter tool's own template, exposed through the `hdrs` and `srcs` output groups. Wire the groups into your own library — `includes` names the registrant's output directory so other sources can use `#import "GeneratedPluginRegistrant.h"` (the `.m` needs no flag: it imports its sibling header with quotes):

```starlark
load("@rules_cc//cc:objc_library.bzl", "objc_library")

flutter_ios_registrant_gen(
    name = "my_registrant",
    application = ":my_app",
    language = "objc",
)

filegroup(name = "registrant_hdrs", srcs = [":my_registrant"], output_group = "hdrs")
filegroup(name = "registrant_srcs", srcs = [":my_registrant"], output_group = "srcs")

objc_library(
    name = "my_registrant_lib",
    hdrs = [":registrant_hdrs"],
    srcs = [":registrant_srcs"],
    includes = ["my_registrant"],
)
```

`exclude_plugins` omits the named implementing packages (`url_launcher_ios`, `url_launcher_macos`, `url_launcher_linux`, `url_launcher_windows`) from `flutter_ios_app`, `flutter_macos_app`, `flutter_linux_app`, and `flutter_windows_app`: their native platform libraries are neither compiled, nor linked, nor registered (no import/include and no registration call). Contrast with `runner_provided_plugins`, which skips compiling and linking the pub library while keeping registration. Android's registrant always registers every collected native plugin. Because the Dart library stays in the app, calling the excluded plugin at runtime throws `MissingPluginException` unless guarded by platform/config checks in Dart; `native_deps` and Dart build-hook libraries are also unaffected and stay in the bundle. A name that is not a native plugin of the target platform is an error listing the valid implementing package names, so a typo fails the build instead of silently shipping an unregistered plugin:

```starlark
flutter_ios_app(
    name = "my_app_ios",
    application = ":my_app",
    bundle_id = "com.example.myapp",
    exclude_plugins = ["deferred_plugin"],
)
```

##### Plugins the runner provides

A runner that links some plugins' native code itself, from its own CocoaPods for example, names their pub packages in `runner_provided_plugins`. The app then neither builds nor links the Apple plugin library the pub hub makes for each of them, so the plugin's code is not linked twice, while the registrant still registers the plugin from the runner's copy. The opt-out is the app's, not a dependency's: a plugin reaches the application through every package that depends on it, a plain `dart_library` included, so a wrapper that empties `FlutterInfo.apple_plugin_libraries` on one path does not keep the library out. For a federated plugin, name the package that holds the iOS code (`moengage_flutter_ios`, not `moengage_flutter`). A name that is no iOS plugin library of the application is an error listing the valid names. `flutter_macos_app` and the Tier 2 runner macros take the same attribute.

```starlark
flutter_ios_app(
    name = "my_app_ios",
    application = ":my_app",
    bundle_id = "com.example.myapp",
    runner_deps = [":pods"],
    runner_provided_plugins = ["moengage_flutter_ios", "onfido_sdk"],
)
```

##### Supplying your own registrant

An app that registers its plugins itself — an Objective-C runner, or a Swift runner with its own registrant — turns the generated one off and links its library into the bundle. `generated_registrant = False` defines no `__<name>_registrant` target and adds no registrant source to the runner: the runner `swift_library` takes only the app's sources. `additional_deps` appends labels to the final bundle's `deps` after the runner, `App.framework` and the native frameworks, so the library that implements the registrant is linked into the app. It is separate from `runner_deps`, which is for libraries the runner's own sources import.

```starlark
load("@rules_cc//cc:objc_library.bzl", "objc_library")
load("@rules_flutter//flutter:ios.bzl", "flutter_ios_app", "flutter_ios_engine")

# The engine the registrant's header imports (`<Flutter/Flutter.h>`), and the app links.
flutter_ios_engine(name = "engine")

# The app's own Objective-C registrant. `generated_registrant = False`
# leaves it out of the runner, and `additional_deps` links it into the app.
# Both libraries are iOS code that only the app builds, through its platform:
# `manual` keeps a wildcard build such as `bazel build //...` from trying to
# build them for the host.
objc_library(
    name = "own_registrant",
    srcs = ["CustomPluginRegistrant.m"],
    hdrs = ["CustomPluginRegistrant.h"],
    includes = ["."],
    tags = ["manual"],
    deps = [":engine"],
)

# A bridging header the Swift runner imports. Listing it here makes the
# header, and the registrant's header it imports, inputs of the runner's
# compile action.
objc_library(
    name = "bridging_header",
    hdrs = ["Runner-Bridging-Header.h"],
    tags = ["manual"],
    deps = [":own_registrant"],
)

flutter_ios_app(
    name = "my_objc_ios_app",
    additional_deps = [":own_registrant"],
    application = ":my_app",
    bundle_id = "com.example.myapp",
    engine = ":engine",
    generated_registrant = False,
    runner_deps = [":bridging_header"],
    # The header's path from the workspace root (this BUILD file is in
    # package `app`): the runner compiles in the execution root, where a
    # file of the main repository has that path.
    swift_copts = [
        "-import-objc-header",
        "app/Runner-Bridging-Header.h",
    ],
)
```

Here `Runner-Bridging-Header.h` imports `CustomPluginRegistrant.h`, and the Swift `AppDelegate` calls `CustomPluginRegistrant.register(with: engineBridge.pluginRegistry)`. `e2e/ios_lock_refusals/app` builds this example.

`swift_copts` is appended to the runner `swift_library`'s `copts` after the flags the macro sets itself (including the auto-discovered `-import-objc-header` when `ios/Runner/Runner-Bridging-Header.h` is present). If you pass `-import-objc-header` yourself in a plain `swift_copts` list (not inside a `select()`, which cannot be inspected at load time), the macro leaves it alone and does not add a second one.

#### Runner sources and bridging header

Without `srcs`, `flutter_ios_app` and `flutter_macos_app` compile every source under `ios/Runner` or `macos/Runner` recursively (dotfiles, dot-directories, and other targets outside `Runner/` such as `ios/RunnerTests` are untouched):

| File pattern under `Runner/` | Compiled as | Notes |
|---|---|---|
| `**/*.swift` | Runner `swift_library` | Subfolders such as `Channels/Battery.swift` included; set `srcs` to restore an explicit list. |
| `**/*.m`, `**/*.mm`, `**/*.c`, `**/*.h` | Internal `objc_library` linked into the runner | Compiled with ARC (`objc_library` default), `-fmodules`, and `-fautolink`. Top-level `GeneratedPluginRegistrant.m` and `GeneratedPluginRegistrant.h` are excluded. Remove duplicate `.m`/`.mm`/`.c` targets from `runner_deps` to avoid duplicate symbols (or set `srcs` explicitly). |
| `Runner-Bridging-Header.h` | Passed via `-import-objc-header` | Template `#import "GeneratedPluginRegistrant.h"` compiles unchanged against a generated stub header when `generated_registrant = True` (always on macOS). |

An Objective-C/C file under `Runner/` that imports `Runner-Swift.h` (or any `*-Swift.h`) fails the build: mixed Swift and Objective-C code in both directions is not built in the runner target. Move the Swift code that Objective-C calls into a separate `swift_library` and pass it in `runner_deps`.

A file a flag names is given by its path from the workspace root, and must also be an input of the runner, for example through a target listed in `runner_deps`, because an undeclared input fails the sandbox. `$(execpath ...)` does not expand there: the file is not a prerequisite of the runner's `copts`, so analysis fails with "is not a declared prerequisite of this rule".

`exclude_plugins` only edits a registrant the macro generates, so combining it with `generated_registrant = False` is an analysis error naming both attributes.

### App icons

On Apple platforms the icon comes from an asset catalog. Xcode compiles the whole `Runner/Assets.xcassets` with one `actool` call: every image, colour and data set goes into the app's `Assets.car`, the set the project names as the app icon becomes the icon, and `actool`'s partial `Info.plist` (the icon's name) is merged into the app's. `flutter_ios_app` and `flutter_macos_app` do the same without reading the Xcode project. They glob the catalog, give its `AppIcon.appiconset` to `rules_apple`'s `app_icons` and the other sets to its `resources`, and `rules_apple` compiles both with one `actool` call into one `Assets.car`. An app that never mentions its catalog ships the icon, the launch image and the images and colours in its tree, the same as `flutter build`, and Bazel rebuilds the app when one of them changes.

What the macros take from `ios/Runner` (and from `macos/Runner` for `flutter_macos_app`):

| In the tree | Taken as | Unless |
|---|---|---|
| `Assets.xcassets/AppIcon.appiconset` | The app icon | You pass `app_icons`, or an `AppIcon.icon` folder exists |
| `AppIcon.icon` (Icon Composer, beside the catalog) | The app icon, and every `.appiconset` is left out (`rules_apple` refuses both). Needs Xcode 26 or newer: with an older Xcode, delete the folder or pass `app_icons` | You pass `app_icons` |
| Other `.appiconset` sets, such as `AppIcon-dev` | Nothing: as alternate icons they would put a dev or staging icon into the store app | You pass them in `app_icons` (iOS: with `primary_app_icon`) |
| Every other set of `Assets.xcassets` (`LaunchImage`, image, colour, data and symbol sets) | Compiled into `Assets.car` | A file whose path is also a string in your `resources` is taken from there instead |
| `*.lproj/*.strings`, `*.lproj/*.stringsdict`, `*.xcstrings` | Translated texts, in their `<lang>.lproj` folders; string catalogs compiled into them. See [Runner files](#runner-files) | You pass `runner_resources` |
| `PrivacyInfo.xcprivacy`, `GoogleService-Info.plist` | The app's privacy manifest and the Firebase file, at the root of the app (iOS) or in `Contents/Resources` (macOS) | You pass `runner_resources`, or a string in `resources` names a file of the same name |
| `Info.plist`, `Runner.entitlements` (iOS), the entitlements pair (macOS), `Base.lproj` storyboards | See the attribute tables above | |

To ship a different icon, pass `app_icons` the files of an `.appiconset` or of an Icon Composer `.icon` bundle. `rules_apple` 4.5+ generates the older sizes from an `.icon` bundle. Name one kind, not both. `app_icons = []` ships no icon, and the other sets of the catalog are still compiled. Every icon set left out gets a warning at load time that names it and says how to use it (as the icon, or on iOS as an alternate icon with `primary_app_icon`); passing `app_icons` ends the warnings. A catalog with icon sets but none called `AppIcon` gives no icon.

`accent_color = "<name>"` makes a colour set of the catalog the app's accent colour, as Xcode's `ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME` does (`flutter create`'s project sets none). It adds `NSAccentColorName` to the `Info.plist` and fails at load time if no `<name>.colorset` is in the catalog or in `resources`. `rules_apple` backend only.

`resources = glob(["ios/Runner/Assets.xcassets/**"])` in an older BUILD file is no longer needed and can be removed. It still builds: the files of the discovered icon set are dropped from that list, so the icon stays the icon, and the other files are taken from `resources` once.

iPad builds (the default `families`, or any `select()`) take the icon from a copy of the set without its iPad 76x76@1x entry and file. `flutter create` puts `Icon-App-76x76@1x.png` there, for iOS older than 10. `actool` prints a notice about it, and `rules_apple`'s filter (4.5.3 and 5.2.0 at least) fails the build on that notice because of a pattern bug. Your files do not change, and Xcode builds the same app from them. The file to leave out is found by its name: a file named like `*76x76@1x*` that is not the iPad 76x76@1x entry, or that entry under another name, fails the build with a message saying what to rename.

Discovery is per platform, and a missing catalog is not an error. A tree made with `flutter create --platforms=ios .` has `ios/Runner/Assets.xcassets` and no macOS counterpart, so the iOS app gets its icon and the macOS app gets the placeholder. If one platform shows your icon and the other does not, check for the catalog first.

macOS icons use the platform's own grid rather than a full-bleed square: the rounded shape sits inset to roughly 824 of the 1024-point canvas, which is what makes it line up with other Dock icons. The rules pass the catalog through untouched.

One `flutter create` quirk is handled for you on macOS. Its `Info.plist` declares `CFBundleIconFile` as an empty string for Xcode to fill in, while `macos_application` generates its own value from the catalog, and Apple's plisttool refuses two different values for one key. The macro drops the empty placeholder. A plist that names a real icon file is left alone, and will still conflict if you also pass `app_icons`.

### Runner files

Xcode copies every file of the Runner target into the app. Besides code, plists and the asset catalog, these are usually the translated texts, the app's privacy manifest and the Firebase file. `flutter_ios_app` and `flutter_macos_app` take them from `ios/Runner` or `macos/Runner` without reading the Xcode project:

- `<lang>.lproj/*.strings` and `<lang>.lproj/*.stringsdict` stay in their `<lang>.lproj` folder. `*.xcstrings` string catalogs are compiled into those folders.
- `PrivacyInfo.xcprivacy` goes to the root of the app (macOS: `Contents/Resources`). Plugin privacy manifests are packaged inside `<plugin>_privacy.bundle` (or the podspec `resource_bundles` name) with a minimal `Info.plist`, so the two don't collide.
- `GoogleService-Info.plist` goes to the same place.

Other files in a `*.lproj` folder, such as a localized storyboard, are not bundled, and the build prints a warning that names them. So are non-source files in other sub folders of the Runner (`Sounds/ding.caf`, `Config/prod.json`); the asset catalog, an `AppIcon.icon` folder and `.xcconfig` build settings are left alone. C++ files (`.cc`, `.cpp`) in sub folders, or `.swift` / Objective-C files left out when you override `srcs`, get a "not compiled" warning too; wrap C++ code in a `cc_library` and pass it in `runner_deps`. Other files of the Runner (sounds, config) still go in `resources`, which ends their warning.

Translated permission texts need one `InfoPlist.strings` per language. Each one holds the `Info.plist` keys it translates. `Info.plist` keeps the base text:

```
/* ios/Runner/de.lproj/InfoPlist.strings */
"NSLocationWhenInUseUsageDescription" = "Zeigt, wo du bist.";
```

iOS shows the German text when the device language is German. Flutter's [internationalization guide](https://docs.flutter.dev/ui/accessibility-and-internationalization/internationalization) also lists the languages in `CFBundleLocalizations` of `Info.plist`.

`runner_resources` takes exactly the files you list, instead of discovering them. `[]` takes none, which gives the bundle the macros built before. For Firebase with one app per flavor, list the flavor's file:

```starlark
flutter_ios_app(
    name = "app_prod",
    runner_resources = glob(["ios/Runner/*.lproj/*.strings"]) + [
        "ios/Runner/PrivacyInfo.xcprivacy",
        "ios/config/prod/GoogleService-Info.plist",
    ],
    ...
)
```

A file that a string in `resources` puts at the same place in the bundle wins over the discovered one. The same name in the same `.lproj` folder counts as the same place, so an older BUILD file with `resources = ["ios/config/prod/GoogleService-Info.plist"]` still builds and ships that file. The build prints a warning naming both files. Listing the one you want in `runner_resources` ends it. The very same path in both places is taken once without a warning. The macros cannot see the files behind a label or a `select()` in `resources`. If that is the very same file, `rules_apple` bundles it once. If it is a different file for the same place, `rules_apple` fails with `Multiple files would be placed at ...`. Set `runner_resources = []`, or list the files there instead.

### App Intents

To ship App Intents, give the Swift library to two attributes. `runner_deps` links it into the runner, so its code is in the binary. rules_apple's `app_intents` (which passes through `**kwargs`) extracts the metadata into the bundle: `Contents/Resources/Metadata.appintents` on macOS, `Metadata.appintents` at the bundle root on iOS. `app_intents` does not link the library, and `runner_deps` does not extract anything, so an app that gives it to only one ships either metadata with no code or code that the system never learns about.

```starlark
swift_library(
    name = "intents",
    srcs = ["Intents/PingIntent.swift"],
    # rules_apple's aspect refuses a library that does not name the framework.
    linkopts = ["-Wl,-framework,AppIntents"],
    module_name = "Intents",
)

flutter_macos_app(
    name = "app",
    app_intents = [":intents"],
    runner_deps = [":intents"],
    # ...
)
```

`e2e/macos_example` and `e2e/ios_example` each build such an app and check the bundle names the intent and the binary links it. When `appintentsmetadataprocessor` fails on a schema validation error, rules_apple's wrapper reports `version.json.sorted: No such file or directory` and hides the processor's own message. Run the processor by hand to read the real error.

### App extensions

Widgets, Control Center controls, share extensions and other app extensions are written in Swift and built with rules_apple's `ios_extension` or `macos_extension`. `flutter_ios_app` and `flutter_macos_app` pass `extensions` through to `ios_application` and `macos_application`, which embed each `.appex` in `PlugIns/` (iOS) or `Contents/PlugIns/` (macOS). Flutter does not run inside an extension: an extension cannot link the Flutter engine or Dart code from these rules. Share data with the app through an App Group instead.

```starlark
load("@rules_apple//apple:ios.bzl", "ios_extension")
load("@rules_swift//swift:swift.bzl", "swift_library")

swift_library(
    name = "widgets_lib",
    srcs = ["extensions/Widgets.swift"],
    linkopts = ["-Wl,-framework,AppIntents"],
    module_name = "Widgets",
)

ios_extension(
    name = "widgets",
    app_intents = [":widgets_lib"],
    bundle_id = "com.example.myapp.widgets",
    entitlements = "extensions/AppGroup.entitlements",
    families = ["iphone"],
    infoplists = ["extensions/Widgets-Info.plist"],
    minimum_os_version = "17.0",
    # The app's version target, which flutter_ios_app makes as <name>_version.
    version = ":my_app_ios_version",
    deps = [":widgets_lib"],
)

flutter_ios_app(
    name = "my_app_ios",
    additional_entitlements = ["extensions/AppGroup.entitlements"],
    application = ":my_app",
    bundle_id = "com.example.myapp",
    extensions = [":widgets"],
)
```

What the extension needs:

- **A version equal to the app's.** rules_apple gives an extension no version unless you pass one, and the system expects an extension's version to match its app's. `flutter_ios_app` and `flutter_macos_app` make the app's version target as `<name>_version` (public), from the pubspec and the build flags. Pass it as the extension's `version`, so a CI build number reaches both. If you give the app your own `version`, give the extension the same one.
- **A bundle id under the app's**, such as `com.example.myapp.widgets`.
- **An Info.plist with the bundle keys.** Besides `NSExtension` and its `NSExtensionPointIdentifier`, give `CFBundleName` (`$(PRODUCT_NAME)`), `CFBundleExecutable` (`$(EXECUTABLE_NAME)`), `CFBundleIdentifier` (`$(PRODUCT_BUNDLE_IDENTIFIER)`) and `CFBundlePackageType` `XPC!`. Without them the simulator refuses to install the app. Use `flutter_apple_plist_values` (from `@rules_flutter//flutter:defs.bzl`) when an extension's `Info.plist` or `.entitlements` uses custom `$(VAR)` placeholders.
- **Its App Intents.** A control's button, an interactive widget or a configurable widget runs an App Intent in the extension, so give the library to the extension's `app_intents` as well as its `deps`. rules_apple 5.2.0's `macos_extension` has no `app_intents` attribute. `e2e/macos_example/patches/` has a patch that adds it; apply it with `single_version_override(module_name = "rules_apple", version = "5.2.0", patch_strip = 1, patches = [...])`. Overrides only apply in the root module, so an app needs the override in its own `MODULE.bazel`; it does not come with rules_flutter.
- **On macOS, a sandbox.** macOS loads a widget or share extension only if its entitlements include `com.apple.security.app-sandbox`.
- **Visibility** to the package of the app target, if it lives elsewhere. `flutter_ios_app` and `flutter_macos_app` must sit in the package that holds `ios/Runner/` or `macos/Runner/`.

An extension can have a higher `minimum_os_version` than the app. rules_apple accepts that without comment and each bundle records its own minimum, so the system skips the extension on an older OS. Control Center controls need iOS 18 or macOS 26; either raise the extension's minimum or include the control in the `WidgetBundle` behind `if #available`, as the examples do.

**App Groups.** Give each extension an `entitlements` file with `com.apple.security.application-groups`, and merge the same file into the app with `additional_entitlements`. A simulator build is not checked against anything, so the group works there. On macOS, the `group.` form needs a provisioning profile that lists the group, and the team-prefixed form (`<TEAM ID>.name`) needs a signature from that team, which a team wildcard profile gives without listing any group. An app signed ad hoc gets neither: it builds, and its extensions register, but writes into the group container are refused.

**Signing.** rules_apple signs each extension in its own target, so the app's `provisioning_profile` does not reach its extensions. Give each extension its own `provisioning_profile`. On macOS, an extension without one is signed with the build's `--@rules_apple//apple/build_settings:signing_certificate_name`, and with none set, ad hoc, so it has no team and loses its App Group even inside a team-signed app. A profile can only grant an App Group if it is made for an explicit App ID that has the group, so a device build with groups needs an App ID and a profile for the app and for each extension, registered in the developer portal. The team wildcard profile (`iOS Team Provisioning Profile: *`) covers any bundle id but grants no App Group, and a device build that asks for an entitlement its profile lacks fails. `e2e/ios_example` has a device variant, `:app_extensions_device`, signed with the wildcard; it leaves the App Group out of the app and its extensions for that reason. On macOS the wildcard is enough with a team-prefixed group: `e2e/macos_example`'s `:app_extensions_team` gives the app and each extension the `Mac Team Provisioning Profile: *` wildcard, and the app writes into its group container. Its profile and group live in a git-ignored `//device` package made from `device.example/`, because the group carries the team id. A macOS `local_provisioning_profile` needs `profile_extension = ".provisionprofile"`; rules_apple otherwise looks for a `.mobileprovision`. `codesign --verify --deep --strict` passes on an app whose extension was signed ad hoc, so it does not catch a missing profile; compare `TeamIdentifier` across the bundles instead, as `:verify_macos_team_signing_test` does.

`e2e/ios_example` and `e2e/macos_example` each build an app with a widget extension holding a widget and a control, and a share extension, and check where each lands, what each declares, and that all share one App Group.

| Extension kind | `NSExtensionPointIdentifier` | Notes |
|---|---|---|
| Widget / Control Center control | `com.apple.widgetkit-extension` | Pass the library with intents to `app_intents` as well as `deps`; Control Center controls need iOS 18+ / macOS 26+. |
| Share extension | `com.apple.share-services` | Use an App Group to share data with the Flutter app. |
| Notification Service Extension | `com.apple.usernotifications.service` | Set `NSExtensionPrincipalClass` to `<module>.NotificationService`, with the `module_name` of the extension's `swift_library` written out: rules_apple does not expand Xcode's `$(PRODUCT_MODULE_NAME)` in an extension's plist (only `flutter_ios_app` does, in the runner's). Link SwiftPM products via `@deps//spm/<identity>:<product>`. |
| Notification Content Extension | `com.apple.usernotifications.content-extension` | Declare `UNNotificationExtensionCategory` under `NSExtensionAttributes`. |
| Action Extension | `com.apple.services` / `com.apple.ui-services` | Set `NSExtensionAttributes` activation rules. |
| Safari Web Extension | `com.apple.Safari.web-extension` | Bundle web resources via `data` / `resources`. |

**SwiftPM packages in extensions.** An extension can link any SwiftPM product from a package in the app's `swiftpm_model.json` using the public hub label `@<hub>//spm/<package identity>:<product>`, without duplicating the package build when the extension uses the same `minimum_os_version` as the app (`-fapplication-extension` is passed on the extension's link step):

```starlark
load("@rules_apple//apple:ios.bzl", "ios_extension")
load("@rules_flutter//flutter:ios.bzl", "IOS_MINIMUM_OS_VERSION", "flutter_ios_app", "flutter_swiftpm_pin")
load("@rules_swift//swift:swift.bzl", "swift_library")

# If no Flutter plugin already uses FirebaseMessaging, request it via extra_products
# on flutter_swiftpm_pin (a package that a plugin brings in, or one of the app's own Package.resolved):
flutter_swiftpm_pin(
    name = "swiftpm_pin",
    extra_products = {"firebase-ios-sdk": ["FirebaseMessaging"]},
)

swift_library(
    name = "notification_service_lib",
    srcs = ["ios/NotificationService/NotificationService.swift"],
    module_name = "NotificationService",
    deps = ["@deps//spm/firebase-ios-sdk:FirebaseMessaging"],
)

ios_extension(
    name = "notification_service",
    bundle_id = "com.example.myapp.NotificationService",
    families = ["iphone", "ipad"],
    infoplists = ["ios/NotificationService/Info.plist"],
    minimum_os_version = IOS_MINIMUM_OS_VERSION,
    version = ":my_app_ios_version",
    deps = [":notification_service_lib"],
)

flutter_ios_app(
    name = "my_app_ios",
    application = ":my_app",
    bundle_id = "com.example.myapp",
    extensions = [":notification_service"],
)
```

Resource bundles declared by those SwiftPM targets flow into the extension's `.appex` bundle, and dynamic binary products (`apple_dynamic_xcframework_import`) are embedded in the host app's `Frameworks/` rather than inside the `.appex`. `e2e/ios_spm_model` builds `//:app_with_extension` with a `NotificationService` extension linking `@deps//spm/firebase-ios-sdk:FirebaseMessaging`.

**CocoaPods pods in extensions (`apple_model`).** When using CocoaPods mode (`apple_model.pin`), `apple_model_hub_targets` creates an `objc_library` for every aggregate target in the Podfile (`@apple_model//:Pods-<Podfile target>`, joining nested targets with `-` — for example `@apple_model//:Pods-Runner-ShareExtension`). See [CocoaPods plugins from the pinned model: Extensions](docs/ios-pods-from-model.md#extensions) for label naming, compiler flags (`-application-extension`), shared release linkage, and single-deployment-target rules.

### Android

```starlark
# MODULE.bazel
bazel_dep(name = "rules_kotlin", version = "2.4.20")

android_model = use_extension("@rules_flutter//flutter:extensions.bzl", "android_model")
android_model.pin(model = "//:android_model.json")
use_repo(android_model, "android_model")

register_toolchains("@android_model//:kotlin_toolchain")
```

```starlark
# BUILD.bazel, beside pubspec.yaml
load("@android_model//:defs.bzl", "flutter_android_app")
load("@rules_flutter//flutter:android.bzl", "flutter_android_pin")
load("@rules_flutter//flutter:defs.bzl", "flutter_application")

flutter_application(name = "my_app", main = "lib/main.dart", tags = ["manual"], deps = [...])

flutter_android_pin(name = "android_pin")

flutter_android_app(name = "app", application = ":my_app")

flutter_android_app(name = "app_release", application = ":my_app", tags = ["manual"], variant = "release")
```

The app has its stock Android project (`flutter create --platforms=android .`). `bazel run
//:android_pin` runs the project's own Gradle wrapper once and writes `android_model.json`; check it
in (see [Keep the pin fresh](docs/android-model.md#keep-the-pin-fresh) for CI checks, update bots, and stale-pin rules). A build takes `android.jar` and the NDK's `llvm-strip` from the Android SDK (`ANDROID_HOME`, with
`--repo_env`) and everything else by the hashes in the pin. Without the SDK, or without a package the
pin names, the package still loads and its other targets build; the Android targets fail when they
are built, saying what to set or which `sdkmanager` command installs what is missing (see
[Without the Android SDK](docs/android-model.md#without-the-android-sdk), and
[the NDK's C toolchains](docs/android-model.md#the-ndks-c-toolchains-rules_android_ndk) for native
code on the Dart side).

| Target | What |
|---|---|
| `//:app` | The debug build as split APKs (an edit rewrites its own split); `bazel run //:app_install` builds the splits and sends the changed ones to a device (one command, no `bazel build` before it). In a release, the one APK of `_apk`. |
| `//:app_apk` | The same app as one APK, as `flutter build apk --debug` gives. After an edit, `//:app` is faster to build: this one packs the whole app again. |
| `//:app_release_apk` | What `flutter build apk --release` gives; with `split_per_abi = True`, `//:app_release_apk_arm64_v8a` and the like; `bazel run //:app_release_install` signs (from `android/key.properties`, `ANDROID_KEYSTORE_*`, or `-- --debug-key`), picks the device ABI with `split_per_abi`, or installs from the bundle with `-- --from-bundle`. |
| `//:app_release_bundle` | What `flutter build appbundle` gives. |
| `//:app_release_mapping`, `_symbols` | R8's mapping file; the Dart symbols (`<application>.<platform>-<arch>.symbols` per ABI) and obfuscation map (`<application>.<platform>-<arch>.obfuscation_map.json`) when the application sets `split_debug_info` and `obfuscate` (output groups `debug_info` and `obfuscation_map`). |
| `//:app_release_sign`, `_bundle_sign` | `bazel run` targets that sign a release whose signing configuration is not the debug one, outside the build. |
| `//:app_release_crashlytics_upload` | `bazel run` target that uploads R8's mapping file and Dart `.symbols` files to Firebase Crashlytics (for release variants with Crashlytics enabled; see [Crash symbols](docs/crash-symbols.md)). |

See [Output files](docs/android-model.md#output-files) for the `bazel-bin/` path of every target alongside the stock Flutter file, plus the fastlane `supply` recipe, and [Release pipelines](docs/release-pipelines.md) for CI signing, TestFlight, Firebase App Distribution, and build provenance attestations.

`flutter_android_app` takes `application`, `variant` (a variant of the Gradle project: `debug`,
`profile`, `release`, `devRelease`, ...), `abis`, `split_per_abi`, `native_built_elsewhere`,
`native_above_min_sdk` (file names of prebuilt Dart-side libraries allowed to target a higher API than
the minSdk; see [the NDK's API level](docs/android-model.md#the-ndks-c-toolchains-rules_android_ndk)),
`aars`, `manifest_values` (manifest placeholders set in Bazel, over the pin's, for values that must not be
pinned), `debug_key` (a `flutter_android_debug_key` of `@rules_flutter//flutter:android.bzl`: the
key that signs debug builds; by default the Gradle file's `signingConfigs.debug` store, see "Debug
key" in [docs/android-model.md](docs/android-model.md)), and `page_size_check` (`"warn"`, `"error"` or `"off"`: 64-bit native libraries not ready for
16 KB memory pages; unset, an error for a release build with targetSdk 35 or higher, see
[docs/android-model.md](docs/android-model.md#16-kb-memory-pages)).
For debug builds, `--@rules_flutter//flutter:android_abis=x86_64` narrows the target's ABIs (and
prunes unselected ABI actions); profile and release builds ignore it. `flutter_dev run` passes the
connected Android device's ABI automatically.
The application id, manifests, resources, SDK levels, signing configuration, flavors and plugins are
the Gradle project's. The version is the application's, as with `flutter build apk --build-name
--build-number`: a CI sets it with `--@rules_flutter//flutter:build_name` and `build_number`, no new
pin needed (see [App version](#app-version)). `flutter_android_apk_test` and `flutter_android_bundle_test` (same `defs.bzl`)
check what was built. Release signing, what differs from the stock outputs, what is not built and
how it fails, and the note for moving from the removed `android_binary`-based macros are in
[docs/android-model.md](docs/android-model.md).

`flutter_android_bundle` (`@rules_flutter//flutter:android.bzl`) is the Dart payload alone for one
ABI: the AOT library, the native libraries of the Dart graph and `flutter_assets`.

#### Android library (AAR) for a native host app

Experimental (see the [API stability policy](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/API-STABILITY.md)).
`flutter_android_aar` packages a `flutter_application` as an Android library, for a native Android
app that embeds a Flutter module (add-to-app). The archive is made by one action over declared
inputs.

```starlark
load("@rules_flutter//flutter:android.bzl", "flutter_android_aar")
load("@rules_flutter//flutter:defs.bzl", "flutter_application")

flutter_application(name = "module", main = "lib/main.dart", deps = [...])

flutter_android_aar(
    name = "module_aar",
    application = ":module",
    android_package = "com.example.module",
    android_abi = "arm64-v8a",
)
```

| Attribute | Meaning |
|---|---|
| `application` | The `flutter_application`; transitioned to the Android platform for `android_abi`. |
| `android_package` | The package written to the AAR's `AndroidManifest.xml`. |
| `android_abi` | `"arm64-v8a"` (default) or `"x86_64"`. An unknown ABI fails analysis naming `android_abi`. |

`<name>.aar` holds `jni/<abi>/libapp.so` (the AOT-compiled Dart library for `android_abi`),
`assets/flutter_assets/`, `AndroidManifest.xml`, an empty `classes.jar` and an empty `R.txt`. It is
a release build whatever `-c` says, or a profile build with `--@rules_flutter//flutter:profile`; there is no
debug AAR. So `bazel build //...` compiles the module ahead of time: tag the target `manual` to leave it out.

A host app built by Bazel from its own pin carries the AAR with
`flutter_android_app(aars = [":module_aar"])` and names the Flutter engine and its Java embedding in
its Gradle file, so that they are in the pin; `e2e/aar_host` is such an app and runs on the emulator
in its test. See "A Flutter module in a native app" in [docs/android-model.md](docs/android-model.md).
The `engine_maven` output group hands out the pinned `flutter.jar` of the rules' own engine
repository, the release or the profile one like the AAR, for a host that is not built from a pin.

### Linux

Run `flutter create --platforms=linux .` first. If `linux/runner/` is missing, the rules use a built-in runner.

```starlark
load("@rules_flutter//flutter:linux.bzl", "flutter_linux_app")

flutter_linux_app(
    name = "my_app_linux",
    application = ":my_app",
    gtk_app_id = "com.example.myapp",
    tags = ["manual"],
)
```

| Attribute | Description |
|---|---|
| `application` | A `flutter_application` target. Required. |
| `app_name` | Binary name. Defaults to the target name. |
| `gtk_app_id` | GTK application id. Defaults to `"com.example.flutter"`. A `linux/runner/` from `flutter create` gets it as `APPLICATION_ID`. |
| `window_title` | Window title. Defaults to `app_name`, then the target name. A `linux/runner/` from `flutter create` sets its own title and ignores this. |
| `generated_registrant` | Generate the plugin registrant from the plugins of `application`, as `flutter pub get` writes it. Defaults to `True`: a checked-in `linux/flutter/generated_plugin_registrant.{cc,h}` is not used. `False` compiles the checked-in pair, which must register every native plugin, or the build fails. See [Windows and Linux known limits](#windows-and-linux-known-limits). |
| `exclude_plugins` | Implementing package names to leave out of the app: their native Linux libraries are neither compiled, nor linked, nor registered. Conflicts with `generated_registrant = False`. |
| `additional_contents` | Map of target label to bundle-relative directory (`""` for the bundle root) for extra files, executables, or directory outputs. Executable bits are preserved and executable targets are marked executable; runfiles of a helper executable are not copied. |

The output directory is `bazel-bin/<package>/<name>/<app_name>/`, here `my_app_linux/my_app_linux/`. The directory named after the target lets several flavours in one package share an `app_name`. To copy writable files into `build/linux/<cpu>/<mode>/bundle/` for downstream packagers (Snapcraft, Flatpak), add `flutter_desktop_export(name = "export_linux", app = ":my_app_linux")` and run `bazel run -c opt //:export_linux` (see [Exporting and packaging desktop apps](docs/desktop-packaging.md)).

```
my_app_linux/
  my_app_linux               GTK runner executable
  lib/
    libapp.so                AOT-compiled Dart
    libflutter_linux_gtk.so  Flutter engine
    *.so                     native plugin libraries, if any
  data/
    flutter_assets/          fonts, images, shaders, asset manifest
    icudtl.dat               ICU data
```

**GTK3 and your C++ toolchain.** rules_flutter ships its own hermetic sysroot for the GTK3 headers and libraries, and links those libraries as explicit files. It adds no `-L` and no `-lgtk-3` flags. Your toolchain's `--sysroot` stays the only owner of libc, libm, and the rest of the C runtime. This matters because a Debian sysroot's `libm.so` is a linker script with absolute paths that `lld` rewrites only for scripts under `--sysroot`; a second sysroot on the search path would break `-lm` with a "no such file" error naming a file that exists.

**Plugins.** Pub plugins with C/C++ sources directly under `linux/` and a `pluginClass` compile into the runner against GTK3 and the engine headers, and Dart build hooks (`hook/build.dart`) bundle into `lib/`. `linux/CMakeLists.txt` is read for `pkg_check_modules(...)` dependencies: baseline GTK3 (`gtk+-3.0`, `glib-2.0`, `gio-2.0`) and built-in Bullseye targets (`gtk+-unix-print-3.0`, `epoxy`, `libpulse`, `libsecret-1`, `ayatana-appindicator3-0.1`) are wired automatically, and custom C/C++ dependencies map via `flutter.linux_pkg_config(modules = ...)` (see [below](#linux-plugins-and-pkg-config-libraries)). Custom compiler flags, CMake downloads, bundled `.so` lists, and FFI `src/` builds still need an overlay or a custom runner; see [Plugin support on Linux](docs/plugin-support.md#linux).

**Run.** On Linux, start the compiled app directly and pass CLI flags after `--`:

```sh
bazel run //:my_app_linux -- --some-app-argument
```

The rule's `args` attribute works automatically. For hot reload, use `flutter_dev` (see [The dev loop](#the-dev-loop)). `bazel run` on another OS prints a clear error instead of starting the binary.

**Symbols.** When `split_debug_info = True` (and `obfuscate = True`) is set on `flutter_application`, `:my_app_linux` forwards `debug_info` and `obfuscation_map` and `:my_app_linux_symbols` (`tags = ["manual"]`) collects the Dart ELF symbols (`<application>.linux-<arch>.symbols` for `lib/libapp.so`) and obfuscation map (`.obfuscation_map.json`).

**Cross-compiling from macOS** works in debug mode only, because Flutter publishes no cross-compiling `gen_snapshot` for desktop targets. See [Cross-compiling](#cross-compiling). For creating Linux packages (`.deb`, `.rpm`, AppImage, Snap, and Flatpak), see [Desktop packaging: Linux](docs/desktop-packaging.md#linux).

```sh
bazel build //:my_app_linux --platforms=@rules_flutter//flutter/platforms:linux_x64
```

<details>
<summary>Composable rules</summary>

```starlark
load("@rules_flutter//flutter:linux.bzl",
    "flutter_linux_bundle",
    "flutter_linux_engine",
    "flutter_linux_registrant_gen",
    "flutter_linux_runner_lib_gen")

flutter_linux_engine(name = "flutter_engine")
flutter_linux_registrant_gen(name = "app_registrant", application = ":my_app")

flutter_linux_runner_lib_gen(
    name = "my_runner",
    engine = ":flutter_engine",
    registrant = ":app_registrant",
    gtk_app_id = "com.example.myapp",
)

flutter_linux_bundle(
    name = "my_linux_app",
    application = ":my_app",
    runner = ":my_runner",
)
```

</details>

#### Linux plugins and pkg-config libraries

For each pub plugin with Linux sources, `flutter.pub` reads `linux/CMakeLists.txt` for required `pkg_check_modules(...)` module names (stripping version constraints like `>=0.18.4` and skipping baseline GTK3 `gtk+-3.0`, `glib-2.0`, `gio-2.0`; non-`REQUIRED` and `if(...)` fallback calls are recorded as notes). Mapped targets attach to `flutter_linux_plugin_library(deps = ...)` only under `@platforms//os:linux`, so non-Linux builds never fetch or configure them.

| Plugin | Library (`pkg-config`) | What to write |
|---|---|---|
| Standard GTK3 plugins (e.g. `url_launcher_linux`) | `gtk+-3.0`, `glib-2.0`, `gio-2.0` | Nothing (linked automatically by the runner) |
| Print plugins (e.g. `printing`) | `gtk+-unix-print-3.0` | Nothing (built-in `@flutter_toolchains//linux_sysroot:gtk+-unix-print-3.0`) |
| Audio plugins (e.g. `audioplayers_linux`) | `libpulse` | Nothing (built-in `@flutter_toolchains//linux_sysroot:libpulse`) |
| OpenGL / EGL plugins | `epoxy` | Nothing (built-in `@flutter_toolchains//linux_sysroot:epoxy`) |
| Secure storage plugins (e.g. `flutter_secure_storage_linux`) | `libsecret-1` | Nothing (built-in `@flutter_toolchains//linux_sysroot:libsecret-1`) |
| System tray plugins (e.g. `tray_manager` <= 0.5.3, `system_tray`) | `ayatana-appindicator3-0.1` | Nothing (built-in `@flutter_toolchains//linux_sysroot:ayatana-appindicator3-0.1`, sets `HAVE_AYATANA`) |
| Custom system / BCR libraries | e.g. `gstreamer-1.0` | Map in root `MODULE.bazel`: `flutter.linux_pkg_config(modules = {"gstreamer-1.0": "//third_party/gstreamer"})` |

If a plugin requires an unmapped module or uses unsupported CMake (`FetchContent`, non-`PkgConfig` `find_package`, unresolved `${...}` outside test blocks), `flutter_test` and Android builds still succeed; only a Linux app reaching that plugin fails with a message naming the plugin, module, and `flutter.linux_pkg_config`:

```starlark
flutter.linux_pkg_config(
    modules = {
        "gstreamer-1.0": "//third_party/gstreamer",
    },
)
```

For workspace plugins, pass `CcInfo`-providing targets directly via `flutter_linux_plugin_library(deps = [...])`.

Built-in libraries are linked dynamically against the host's ABI and are not copied into `lib/` in the app bundle. End-user Linux machines (and `.deb` package `Depends:`) need the matching runtime packages:

| Feature / plugin | `pkg-config` module | Runtime system package (Debian / Ubuntu) |
|---|---|---|
| Flutter Linux runner & GTK3 plugins | `gtk+-3.0`, `glib-2.0`, `gio-2.0`, `gtk+-unix-print-3.0` | `libgtk-3-0`, `libglib2.0-0` |
| Audio plugins | `libpulse` | `libpulse0` |
| OpenGL / EGL plugins | `epoxy` | `libepoxy0` |
| Secure storage (`flutter_secure_storage_linux`) | `libsecret-1` | `libsecret-1-0` |
| System tray (`tray_manager` <= 0.5.3, `system_tray`) | `ayatana-appindicator3-0.1` | `libayatana-appindicator3-1` |

### Windows

Run `flutter create --platforms=windows .` first. If `windows/runner/` is missing, the rules use a built-in runner.

```starlark
load("@rules_flutter//flutter:windows.bzl", "flutter_windows_app")

flutter_windows_app(
    name = "my_app_windows",
    application = ":my_app",
    tags = ["manual"],
)
```

| Attribute | Description |
|---|---|
| `application` | A `flutter_application` target. Required. |
| `app_name` | Binary name. Defaults to the target name. |
| `generated_registrant` | Generate the plugin registrant from the plugins of `application`, as `flutter pub get` writes it. Defaults to `True`: a checked-in `windows/flutter/generated_plugin_registrant.{cc,h}` is not used. `False` compiles the checked-in pair, which must register every native plugin, or the build fails. See [Windows and Linux known limits](#windows-and-linux-known-limits). |
| `exclude_plugins` | Implementing package names to leave out of the app: their native Windows libraries are neither compiled, nor linked, nor registered. Conflicts with `generated_registrant = False`. |
| `additional_contents` | Map of target label to bundle-relative directory (`""` for the bundle root) for extra files, executables, or directory outputs. Runfiles of a helper executable are not copied. |

The output directory is `bazel-bin/<package>/<name>/<app_name>/`, here `my_app_windows/my_app_windows/`. The directory named after the target lets several flavours in one package share an `app_name`. To copy writable files into `build/windows/<cpu>/runner/Release/` for `dart run msix:create --build-windows false` or Inno Setup, add `flutter_desktop_export(name = "export_windows", app = ":my_app_windows")` and run `bazel run -c opt //:export_windows` (see [Exporting and packaging desktop apps](docs/desktop-packaging.md)).

```
my_app_windows/
  my_app_windows.exe     Win32 runner executable
  flutter_windows.dll    Flutter engine
  data/
    app.so               AOT-compiled Dart, as ELF (release / profile)
    flutter_assets/      fonts, images, shaders, asset manifest
    icudtl.dat           ICU data
```

For packaging a release app on Windows (Visual C++ runtime DLLs, Authenticode `signtool` signing, Inno Setup, and MSIX), see [Desktop packaging: Windows](docs/desktop-packaging.md).

**Plugins.** Pub plugins with C/C++ sources directly under `windows/` and a `pluginClass` are wired into the runner with the engine headers. `windows/CMakeLists.txt` is read for literal `target_link_libraries(...)` system libraries, linked alongside CMake's 10 standard Windows libraries and `dwmapi.lib` (and overridable without an overlay via `windows_plugin_link_libs`, see [below](#windows-plugins-and-system-libraries)). NuGet packages, custom compiler flags, CMake downloads, bundled `.dll` lists, and FFI `src/` builds still need an overlay or a custom `cc_binary` runner (`e2e/plugin_example//:windows_bundle_build_test` runs in `e2e-windows` CI); see [Plugin support on Windows](docs/plugin-support.md#windows).

**Run.** On Windows, start the compiled app directly (no bash required) and pass CLI flags after `--`:

```sh
bazel run //:my_app_windows -- --some-app-argument
```

The rule's `args` attribute works automatically. For hot reload, use `flutter_dev` (see [The dev loop](#the-dev-loop)). `bazel run` on another OS prints a clear error instead of starting the binary.

**Symbols.** When `split_debug_info = True` (and `obfuscate = True`) is set on `flutter_application`, `:my_app_windows` forwards `debug_info` and `obfuscation_map` and `:my_app_windows_symbols` (`tags = ["manual"]`) collects the Dart ELF symbols (`<application>.windows-<arch>.symbols` for `data/app.so`) and obfuscation map (`.obfuscation_map.json`). Native C++ symbols for `<app_name>.exe` on Windows are `.pdb` files in stock MSVC builds (not emitted by non-`dbg` runner builds here).

<details>
<summary>Composable rules</summary>

```starlark
load("@rules_flutter//flutter:windows.bzl",
    "flutter_windows_bundle",
    "flutter_windows_engine",
    "flutter_windows_registrant_gen",
    "flutter_windows_runner_lib_gen")

flutter_windows_engine(name = "flutter_engine")
flutter_windows_registrant_gen(name = "app_registrant", application = ":my_app")

flutter_windows_runner_lib_gen(
    name = "my_runner",
    engine = ":flutter_engine",
    registrant = ":app_registrant",
)

flutter_windows_bundle(
    name = "my_windows_app",
    application = ":my_app",
    runner = ":my_runner",
)
```

</details>

#### Windows plugins and system libraries

For each pub plugin with Windows sources, `flutter.pub` reads `windows/CMakeLists.txt` for literal library names in `target_link_libraries(...)` of the plugin target (stripping optional `.lib` and ignoring `flutter`, `flutter_wrapper_*`, `gtest*`, `gmock*`, and `if(${include_..._tests})` test blocks). The Windows runner compiles the runner and plugin sources with `FLUTTER_PLUGIN_IMPL` and `_WIN32_WINNT=0x0A00`, and links those libraries alongside `dwmapi` and CMake's standard Windows libraries (`kernel32`, `user32`, `gdi32`, `winspool`, `shell32`, `ole32`, `oleaut32`, `uuid`, `comdlg32`, `advapi32`).

If a plugin's `windows/CMakeLists.txt` uses constructs outside static resolution (`FetchContent`, NuGet, imported targets, or unresolved `${...}` variables outside test blocks), `flutter_test` and non-Windows builds still succeed; only a Windows app reaching that plugin fails. Override its linked system libraries in `MODULE.bazel` (clears the unsupported CMake diagnostic), or replace its `BUILD.bazel` via `flutter.plugin_overlays`:

```starlark
flutter.pub(
    name = "deps",
    lock = "//:pubspec.lock",
    windows_plugin_link_libs = {
        "webview_windows": ["shlwapi", "version"],
    },
)
```

### Windows and Linux: known limits

Windows and Linux apps are beta. Some of their builds are green although the app is not complete. Each Windows or Linux app prints a notice when Bazel analyses it, with a line for each limit below that touches the app:

```
DEBUG: ...: //:my_app_windows: Windows apps are beta in rules_flutter. Known limits: <this section>
  - data folder: %APPDATA%\my_app_windows. Stock Flutter uses CompanyName and ProductName of Runner.rc.
  - FFI plugins: sodium_libs. Check that their libraries are in the bundle.
  Turn this off: --@rules_flutter//flutter:desktop_beta_notice=false
```

- **Windows version resource** ([#452](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/452)). `windows/runner/Runner.rc` is not compiled, so the `.exe` has no `CompanyName` and no `ProductName`. `path_provider_windows` builds the data folder from these two, so the app uses `%APPDATA%\<app_name>`, not `%APPDATA%\<CompanyName>\<ProductName>` as with `flutter build windows`. The notice names the folder when the app has `path_provider_windows`.
- **Plugin registrant** ([#454](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/454)). `flutter_linux_app` and `flutter_windows_app` generate `flutter/generated_plugin_registrant.cc` and `.h` from the plugins of the app, in the order `flutter pub get` writes them, and do not use a checked-in `linux/flutter/` or `windows/flutter/` copy, so a stale one cannot leave a plugin unregistered. With `generated_registrant = False` they compile the checked-in copy, for one edited by hand: a native plugin that it does not register would be compiled and never registered (`MissingPluginException` at run time), so the build fails and names the plugin. The fix is `flutter pub get` in the app folder, which writes the file again; check it in. The Tier 2 runner rules check a checked-in registrant they are given in the same way.
- **Plugin libraries** ([#461](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/461)). The prebuilt DLLs and `.so` files a plugin names in its CMake file, and the libraries of FFI plugins, are not copied into the bundle. The app fails when it loads them. The notice names the app's FFI plugins.

The switches, for `.bazelrc`:

```
# No beta notice.
common --@rules_flutter//flutter:desktop_beta_notice=false
# No check of a checked-in plugin registrant.
build --features=-flutter_registrant_check
```

Bazel prints the notice only when it analyses the app again, and `--ui_event_filters=-debug` hides it.

### Web

Run `flutter create --platforms=web .` first so `web/` has its `index.html`, `manifest.json`, and icons. Add `flutter_web_sdk` to `use_repo`.

```starlark
load("@rules_flutter//flutter:web.bzl", "flutter_web_app")

flutter_web_app(
    name = "my_app_web",
    package_name = "my_app",
    main = "lib/main.dart",
    pubspec_srcs = glob(["assets/**"]),
    tags = ["manual"],
    deps = ["@deps//:flutter"],
)
```

Unlike the other platforms, the web macro takes `main` and `deps` directly rather than a `flutter_application`. Web compilation goes through dart2wasm or dart2js, which is a different pipeline from the AOT one. A debug build of a web app (`bazel build`, or with `-c dbg`) compiles the whole program with its `compiler` (dart2wasm by default) after every edit; `flutter_dev run -d chrome` (see [The dev loop](#the-dev-loop)) is the fast way during development.

| Attribute | Description |
|---|---|
| `package_name` | The Dart package name. Defaults to the pubspec's name, as on `flutter_application`. |
| `deps` | `dart_library` or `flutter_library` targets. Required. |
| `main` | The entry point. Defaults to `"lib/main.dart"`. It can sit outside the package's `lib/`; list any file it imports by relative path in `srcs`. |
| `pubspec`, `pubspec_srcs`, `pub_packages` | As on `flutter_application`. `pubspec` defaults to the package's `pubspec.yaml`, and the macro adds the files under `web/` to `pubspec_srcs`. See [Assets](docs/assets.md). |
| `base_href` | Substituted for `$FLUTTER_BASE_HREF` in `web/index.html`. Defaults to `"/"`. |
| `web_defines` | Values for `{{NAME}}` placeholders in `web/index.html` and `web/flutter_bootstrap.js`, as `flutter build web --web-define` takes them. |
| `js_fallback` | Whether the dart2js fallback for browsers without WasmGC is compiled beside the WASM build. `"auto"` (default) compiles it in profile and release and skips it in a debug build, `-c dbg` or no `-c`, as `flutter run -d chrome --wasm` does; `"true"` and `"false"` hold in every mode. The fallback is a second whole-program compile, as costly in time and memory as the WASM one. Without it the app starts in current versions of Chrome, Edge, Firefox and Safari; where it cannot start, the page of a debug build says why. Both need the `flutter.js` of the bundle: in a debug build, a page that loads another one, from a CDN for example, stays blank in Firefox and Safari. |
| `pwa` | Ship `flutter_service_worker.js` and register it. Defaults to `True`. The worker adds no offline caching. Like `flutter build web`, which [deprecated its caching worker](https://github.com/flutter/flutter/issues/156910), it unregisters itself and reloads its clients, which frees visitors still holding a caching worker from an older deployment. |

**A debug build as modules (experimental).** `debug_compiler = "dartdevc"` on a target, or `build --@rules_flutter//flutter:web_debug_compiler=dartdevc` in `.bazelrc` for every web app, compiles a debug build as `flutter run -d chrome` does: each library becomes a module of JavaScript, and an edit compiles the edited library and your app's entry, not the whole program. The output is still one directory to serve, with the modules under `modules/`. The page renders with CanvasKit. `package:flutter` comes [compiled in advance](#packageflutter-compiled-in-advance); where it does not, the first build compiles it and costs more than a whole-program debug build, and later builds take it from the cache. The page has its price too: each start loads the whole framework as JavaScript, about 15 billion instructions in Chrome for a small app, where a dart2wasm debug build takes 3. An edit is much cheaper to build, and a page that you open anew after it gives a part of that back. A target that sets what only a whole-program compile has (`minify_js`, `optimization_level_wasm`, `js_fallback`, `renderer = "skwasm"`, `dump_info` and the like) keeps its `compiler` under the setting, and the build says so; with `debug_compiler = "dartdevc"` on the same target it fails. Profile and release builds are not affected.

The macro always compiles with dart2wasm and renders with skwasm. Compiler settings such as `optimization_level_wasm` and `minify_wasm` pass through to `flutter_web_bundle`. For dart2js or CanvasKit, use `flutter_web_bundle` directly.

Most of the work of a release WASM compile is `wasm-opt`, the optimizer that runs after dart2wasm. It is an action of its own, `FlutterWasmOpt`, which an edit skips when the generated module stays the same. A pull request that only has to know that the app compiles and starts can leave it out (experimental):

```
bazel build -c opt //app --@rules_flutter//flutter:unoptimized_wasm
```

Such a bundle is not for shipping: its module is about four times as large, and slower. The build prints that for each web app, `flutter_dist` refuses it, and a rule of yours that uploads a bundle can read `FlutterWebInfo.unoptimized_wasm`. The dart2wasm action is the one of the release build, so a release after the pull request finds it in a shared cache. The setting changes nothing in a debug build or under dart2js.

The project's `web/` directory, beside its `pubspec.yaml`, is read by the Flutter tool's own code, as `flutter build web` reads it, so raw `flutter create` output works unchanged. `web/index.html` and the optional `web/flutter_bootstrap.js` are templates: `{{flutter_js}}`, `{{flutter_build_config}}`, `$FLUTTER_BASE_HREF` and the other placeholders are substituted, and an unknown placeholder is left in place with a warning. The rest of `web/` is copied into the bundle root. The page title and the manifest are what `web/index.html` and `web/manifest.json` say, and `version.json` comes from the pubspec's `version` or from `build_name` and `build_number`. One project directory holds one web app; to build another from the same package, give it a directory of its own with a `pubspec.yaml` and a `web/`, and point `flutter_web_bundle`'s `pubspec` at it.

<details>
<summary>Composable rules</summary>

```starlark
load("@rules_flutter//flutter:web.bzl", "flutter_web_bundle")

# WASM, the default:
flutter_web_bundle(
    name = "my_app_web",
    package_name = "my_app",
    main = "lib/main.dart",
    deps = ["@deps//:flutter"],
)

# JavaScript, for wider browser support:
flutter_web_bundle(
    name = "my_app_web_js",
    package_name = "my_app",
    main = "lib/main.dart",
    compiler = "dart2js",
    renderer = "canvaskit",
    deps = ["@deps//:flutter"],
)
```

</details>

#### Content-Security-Policy

A `<meta http-equiv="Content-Security-Policy">` in `web/index.html` applies both to the built bundle and to the dev loop (`flutter_dev run -d chrome`), because the stock tool serves the same page. Measured on `e2e/web_example` with Flutter 3.47:

| Policy | Built bundle (WASM) | Dev loop (DDC) |
|---|---|---|
| `script-src 'self' 'wasm-unsafe-eval'` | Renders | Blank page |
| `script-src 'self' 'unsafe-inline' 'wasm-unsafe-eval'` | Renders | Renders |

The dev loop needs `'unsafe-inline'`. Adding `'unsafe-eval'` instead changes nothing. The failure is silent: DWDS connects, the VM service answers, every module loads, no CSP violation reaches the console, and the app never paints. `connect-src 'self' ws: wss:` is enough for the dev loop's WebSocket.

As `flutter build web` does, every web compile carries `FLUTTER_WEB_CANVASKIT_URL=https://www.gstatic.com/flutter-canvaskit/<engine revision>/`, the engine's default CanvasKit location, unless `defines` set the key or `use_local_canvaskit = True` (`--no-web-resources-cdn`). The plugin registrant the web program imports is the tool's: the web plugins of `deps`, sorted by package name, registered with the registrar, which is then installed as the platform message handler; an app without a web plugin imports the tool's empty one. `flutter build web` registers the web plugins of dev dependencies too; under the rules a plugin is registered when it is in `deps`, so a dev dependency's web plugin (`flutter_native_splash`, say) is registered only if `deps` name it.

A bundle served under `default-src 'self'` must also serve its own renderer, with `use_local_canvaskit = True`. Otherwise the engine's fetch of `skwasm.js` from `www.gstatic.com` is blocked and the page stays blank. Flutter's font fallback from `fonts.gstatic.com` is blocked too, which is harmless unless the app needs those glyphs.

So a policy strict enough to be useful cannot live in the dev loop's `web/index.html` today, because the dev loop reads the same file. If you need one, build the production bundle with `flutter_web_bundle` from a project directory of its own, whose `pubspec.yaml` and `web/index.html` carry the policy. `e2e/web_example/custom_boot`'s `inline_boot` is built that way.

### Cross-compiling

`gen_snapshot`, the AOT compiler, runs on the host and produces code for the target. Flutter publishes a different binary per host and target pair, and not every pair exists.

| Host | Target | AOT (release / profile) | JIT (debug) | Notes |
|---|---|:---:|:---:|---|
| macOS | macOS | Yes | Yes | Native build |
| macOS | iOS | Yes | Yes | `rules_apple` handles the transition |
| macOS | Android | Yes | Yes | The Android rules handle the transition |
| macOS | Linux x64 | No | Yes | Needs an LLVM cross-toolchain |
| macOS | Windows | No | Dart side only | No C++ toolchain is known to work |
| macOS | Web | Yes | n/a | Web uses dart2wasm or dart2js, not gen_snapshot |
| Linux | Linux | Yes | Yes | Native build |
| Linux | Android | Yes | Yes | The Android rules handle the transition |
| Linux | iOS | No | Yes | Debug/JIT kernel only; AOT requires a Darwin-target `gen_snapshot` (macOS host) |
| Linux | macOS | No | Yes | Debug/JIT kernel only; AOT requires a Darwin-target `gen_snapshot` (macOS host) |
| Linux | Windows | No | Dart side only | No C++ toolchain is known to work |
| Linux | Web | Yes | n/a | |
| Windows | Windows | Yes | Yes | Native build |
| Windows | Android | Yes | Yes | The Android rules handle the transition |
| Windows | macOS | No | Yes | Debug/JIT kernel only; AOT requires a Darwin-target `gen_snapshot` (macOS host) |
| Windows | Linux x64 | No | Dart side only | No C++ toolchain is known to work |
| Windows | Web | Yes | n/a | |

The gap is desktop-to-desktop and non-macOS-to-Apple AOT:
- **Apple release and profile AOT (`ios_*`, `macos_*`) requires a macOS host (or a Darwin-target `gen_snapshot`).** Each `gen_snapshot` binary has its target OS and ABI compiled in at build time (`DART_TARGET_OS_*` in the Dart VM); `--snapshot_kind=app-aot-macho-dylib` only selects the Mach-O container format and does not change the generated machine code's target ABI. In particular, Apple arm64 reserves register `x18` for the platform and uses a different FFI argument ABI from Linux/Android arm64, and `dart:ui` calls the Flutter engine through `@Native` FFI. Because Flutter only publishes Darwin-targeted `gen_snapshot` binaries for macOS hosts, release and profile AOT builds for iOS and macOS are only registered on macOS hosts and fail at analysis on Linux and Windows. Debug/JIT compiles platform-independent kernel `.dill` with `frontend_server` and works from Linux and Windows.
- **Desktop to desktop:** there is no release or profile AOT cross-compile between desktop OSes (macOS, Linux, Windows), because Flutter does not publish cross-OS desktop `gen_snapshot` binaries. Build release and profile on the target OS.
- **Debug bundles across desktops:** macOS to Linux x64 works, with the toolchains of the `llvm` module as in `e2e/cross_compile_example`. There is no toolchain for Linux arm64 from another host. For the other pairs the `flutter_application` builds in debug, but the app's C++ runner does not: the runner of a Windows app gets MSVC flags (`/D_WIN32_WINNT=0x0A00`), which `clang++` takes for file names, and the Linux toolchain of `llvm` 0.8.19 does not build on Windows (`unistd.h` is missing).
- **C build hooks:** a macOS debug kernel on a Linux or Windows host needs an Apple C++ toolchain as soon as a package of the app compiles C in a build hook. Without one the build stops with `No matching toolchains found` for `@bazel_tools//tools/cpp:toolchain_type`.
- **Linux arm64 and macOS x64 hosts:** debug apps, web apps and tests work. Release and profile apps do not; see [Hosts](../docs/SUPPORT.md#hosts).
- **iOS and macOS apps build on a Mac only.** On a Mac, debug apps for the iOS simulator and for macOS also build in a Linux container, with the Mac's own Xcode: see [Flutter apps from a container](docs/flutter-container.md). `flutter_ios_app` and `flutter_macos_app` need Xcode and `rules_apple`, so a Linux or Windows host builds their Dart side (debug kernels) but no `.ipa` or `.app`. The `xtool` backend, which assembled them on Linux, was removed in 1.0.0; see [docs/upgrading.md](../docs/upgrading.md).

### Release builds and permissions

`flutter create`'s scaffold grants network access in debug and profile builds only, and these rules reproduce that. An app that reaches the network in a debug build can be offline under `-c opt` with no build error, no exception, and nothing in its log. The same shape exists on every platform, because in every case the debug-only grant is for the Dart VM service, not for the app:

| Platform | What debug has that release does not | Why |
|---|---|---|
| macOS | `com.apple.security.network.server` and `com.apple.security.cs.allow-jit` in `DebugProfile.entitlements`, which profile builds use too. `Release.entitlements` has only `app-sandbox`. | The sandbox must let the VM service bind and the JIT map executable pages. |
| Android | `android.permission.INTERNET`, from `android/app/src/debug/AndroidManifest.xml` (and `src/profile/` in profile builds). | Android enforces `INTERNET` at the kernel level. Without it the VM service cannot bind even a loopback socket. |
| iOS | `NSBonjourServices` and `NSLocalNetworkUsageDescription`, merged in by these rules for non-release builds. | The engine advertises the VM service over mDNS. |

An app that uses the network for itself has to say so once, in a way that applies to every compilation mode:

```starlark
flutter_macos_app(
    name = "my_app_macos",
    application = ":my_app",
    bundle_id = "com.example.myapp",
    additional_entitlements = ["entitlements/Network.entitlements"],
)

flutter_ios_app(
    name = "my_app_ios",
    application = ":my_app",
    bundle_id = "com.example.myapp",
    additional_entitlements = ["entitlements/Network.entitlements"],
)
```

On Android the permission goes where a stock app has it: `<uses-permission
android:name="android.permission.INTERNET"/>` in `android/app/src/main/AndroidManifest.xml`. The
manifests of the variant are merged as AGP merges them.

where `entitlements/Network.entitlements` is an ordinary plist:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>com.apple.security.network.client</key>
	<true/>
	<key>com.apple.security.network.server</key>
	<true/>
</dict>
</plist>
```

These attributes add to whichever base file the compilation mode selected, so one declaration covers debug and release, and the `flutter create` files stay untouched. A key the base already has with the same value is deduplicated, so declaring `network.server` above is safe even though `DebugProfile.entitlements` already grants it. A key the base has with a different value is an error naming the key and both files.

Note that `com.apple.security.network.client` is in neither scaffold file. Most Flutter apps go through `NSURLSession`, which the sandbox exempts. A raw socket is not exempt, so if you open one, you need this key.

**iOS local network privacy.** iOS 14 and later gate LAN access behind `NSLocalNetworkUsageDescription` and `NSBonjourServices`. The rules add both to non-release builds for the VM service and drop them in release. An app that needs LAN access for itself declares them in `ios/Runner/Info.plist`, where they survive into `-c opt`. The rules merge the VM service keys into that file, keeping your usage description and adding `_dartVmService._tcp` to your Bonjour list. The iOS simulator does not enforce local network privacy, so only a physical device tells you whether these keys are right.

**Info.plist and entitlements variables.** `flutter_ios_app` and `flutter_macos_app` substitute `$(VAR)`, `${VAR}`, and `$(VAR:default=x)` placeholders outside `<!-- ... -->` XML comments across `Info.plist` (discovered or custom) and entitlements files (base and `additional_entitlements`) before `rules_apple` bundles them. Variable names must match `[A-Za-z_][A-Za-z0-9_]*` (names containing `=` or whitespace fail analysis). Built-in `rules_apple` variables (`PRODUCT_NAME`, `BUNDLE_NAME`, `TARGET_NAME`, `EXECUTABLE_NAME`, `PRODUCT_BUNDLE_IDENTIFIER`, `PRODUCT_BUNDLE_PACKAGE_TYPE`, `AppIdentifierPrefix`, `CFBundleIdentifier`, and `:rfc1034identifier` variants) and `FLUTTER_BUILD_NAME` / `FLUTTER_BUILD_NUMBER` are preserved for downstream steps, `$(DEVELOPMENT_LANGUAGE)` uses `development_language` (default `"en"`), and any unknown placeholder outside XML comments fails the build naming the variable and file.

```starlark
config_setting(name = "prod", values = {"define": "flavor=prod"})

flutter_ios_app(
    name = "my_app_ios",
    application = ":my_app",
    bundle_id = "com.example.myapp",
    development_language = "fr",
    info_plist_values = select({
        ":prod": {"APP_DISPLAY_NAME": "My App"},
        "//conditions:default": {"APP_DISPLAY_NAME": "My App (Dev)"},
    }),
    info_plist_value_files = {
        "MAPS_API_KEY": "config/maps_key.txt",
    },
)
```

Values are XML-escaped (`&`, `<`, `>`, `"`, `'`) and cannot themselves contain `$(...)` or `${...}` references. Values in `info_plist_value_files` are read from disk inside the build action so they never appear on the command line; however, every substituted value is still embedded in the built app bundle (`Info.plist` / entitlements) and stored in Bazel's action outputs and remote cache, so `info_plist_value_files` are **not** true secrets. For standalone `rules_apple` targets such as app extensions, use `flutter_apple_plist_values` from `@rules_flutter//flutter:defs.bzl`.

**Check the artifact.** A `build_test` cannot see any of this. Read the built app:

```sh
# macOS: the entitlements codesign embedded
unzip -oq bazel-bin/my_app_macos.zip -d /tmp/app && \
  codesign -d --entitlements - "/tmp/app/My App.app"

# Android: the compiled manifest inside the APK
aapt2 dump xmltree --file AndroidManifest.xml bazel-bin/my_app_android.apk

# iOS: the processed Info.plist inside the .ipa
unzip -oq bazel-bin/my_app_ios.ipa -d /tmp/ipa && \
  plutil -p "/tmp/ipa/Payload/my_app_ios.app/Info.plist"
```

Build with `-c opt` first: a plain `bazel build` is a debug build and takes the debug side of each of these choices. `e2e/macos_example`, `e2e/android_example`, and `e2e/ios_example` each have a test that reads the built artifact this way.

For distribution profiles, `.xcarchive` packaging with dSYMs, and TestFlight / App Store Connect uploads on iOS, see [Releasing an iOS app to TestFlight and the App Store](docs/ios-release.md).

## Rules reference

The core rules load from `@rules_flutter//flutter:defs.bzl`.

### flutter_library

Collects the Dart sources and the package's own files for a Flutter package. It does not compile anything. It carries `DartInfo` and `FlutterInfo` to whatever depends on it.

```starlark
flutter_library(
    name = "my_lib",
    srcs = glob(["lib/**/*.dart"]),
    deps = ["@deps//:some_package"],
    data = ["pubspec.yaml"] + glob(["assets/**"]),
    package_name = "my_lib",
)
```

| Attribute | Description |
|---|---|
| `srcs` | Dart source files. Required. |
| `deps` | `dart_library` or `flutter_library` targets. |
| `data` | The package's own files outside `lib/`: its `pubspec.yaml`, its licence, and the files its pubspec names (assets, fonts, shaders). The `flutter_library` macro adds its Bazel package's `pubspec.yaml`; a rule used directly must list it, or the assets of packages reached only through this one are not bundled. An app whose pubspec depends on the package bundles them at `packages/<package_name>/...`, as `flutter build` does. See [Assets](docs/assets.md). |
| `package_name` | The Dart package name. Defaults to the last component of the Bazel package path. |
| `language_version` | The Dart language version. By default, in a project of a `flutter.pub` lock (its directory, a workspace member, a `path:` package), the one `pub get` writes: the lower bound of `environment: sdk:` in `pubspec.yaml`. Otherwise, the one the libraries of the app's own package state; without one, the SDK's. A library and an app of one package that state different ones fail the build. |

### flutter_application

Compiles a Flutter app. In debug mode it produces a kernel `.dill` for the JIT. Otherwise it produces AOT native code. Either way it also builds the `flutter_assets/` bundle. The platform macros consume its `FlutterApplicationInfo`.

```starlark
flutter_application(
    name = "my_app",
    package_name = "my_app",
    main = "lib/main.dart",
    srcs = glob(["lib/**/*.dart"]),
    pubspec_srcs = glob(["assets/**"]),
    deps = [
        ":my_lib",
        "@deps//:flutter",
    ],
    native_deps = [":my_native_lib"],
)
```

| Attribute | Description |
|---|---|
| `main` | The entry point. Required. It can sit outside the package's `lib/`, as `flutter run -t` allows: `test_driver/app.dart`, say. See [Hot reload and hot restart](#hot-reload-and-hot-restart). A `main` that a library in `deps` lists in its `srcs` (all of `lib/` in one `flutter_library`) is that library's: the app compiles it once, in the library. |
| `package_name` | The Dart package name. Defaults to the pubspec's name: in a project of a `flutter.pub` lock whose `pubspec` is the package's own, the `name:` of `pubspec.yaml`, and another value fails, naming both; elsewhere the target's name. It keys the compiled libraries under stable `package:` URIs, which hot reload matches against, and resolves `package:<self>/...` imports. |
| `srcs` | Other Dart sources in the app package, including generated ones. List here any file a `main` outside `lib/` imports by relative path. |
| `deps` | `dart_library` or `flutter_library` targets. |
| `pubspec` | The app's `pubspec.yaml`, which says what the asset bundle holds. Its directory is the project directory. Defaults to the package's `pubspec.yaml`. See [Assets](docs/assets.md) and [pubspec.yaml and BUILD: who reads what](docs/assets.md#pubspecyaml-and-build-who-reads-what). |
| `pubspec_srcs` | The files the pubspec names: assets, fonts, shaders, and `l10n.yaml` with the files it names. A named file that is not listed fails the build, naming it. |
| `pub_packages` | Packages of the lock (a `flutter_pub_packages` target) for the package config the bundle reads: `@<hub>//packages:main`, those the project's regular dependencies reach, or `@<hub>//packages`, every one, dev dependencies too, as `pub get` writes it. By default the `packages:main` of the `flutter.pub` hub whose lock is in the target's package, or else in the nearest enclosing package (a pub workspace member), or else of the hub the first of `deps` from one belongs to. Hubs declared with the same `lock` (an iOS plugin mode's twin) give the first one's; a package holding two different locks leaves it to the first dependency. |
| `asset_transformers` | The executables run for the pubspec's asset `transformers`, each mapped to the package name the pubspec gives: `{":binary": "package"}`. |
| `build_name`, `build_number` | `--build-name` and `--build-number`; by default the pubspec's `version`. The flags `--@rules_flutter//flutter:build_name` and `build_number` win over them. They reach `version_file`, the `version.json` of Linux and web bundles, the Android app (`flutter_android_app`), the iOS and macOS apps (`flutter_ios_app`, `flutter_macos_app`) and, on Flutter 3.47 and later, the `FLUTTER_BUILD_NAME` and `FLUTTER_BUILD_NUMBER` Dart defines; not yet the Windows packaging. See [App version](#app-version). |
| `flavor` | The application flavor, e.g. `"dev"` or `"prod"`. Sets `FLUTTER_APP_FLAVOR` and bundles the pubspec's assets for that flavor, as `flutter build --flavor` does. Default `""` (no flavor). |
| `default_flavor` | The flavor when `flavor` is unset; an explicit `flavor` wins. Defaults to the pubspec's `flutter: default-flavor:` in a project of a `flutter.pub` lock whose `pubspec` is the package's own, where another value fails and `""` written out builds without a flavor. Elsewhere default `""`. |
| `native_deps` | Shared libraries to bundle for `dart:ffi`. |
| `defines` | Dart environment defines, the `-D` flags. |
| `dart_defines` | A `dart_defines` target: Dart environment defines from `.json`/`.env` files, `-D` flagfiles and values. See *Defines files and `dart_defines`* below. |
| `defines_files` | Files of Dart environment defines in `.json` or `.env` format; a spelling of `dart_defines` (the `flutter_application` macro makes a `<name>_dart_defines` target of them). Content is parsed in an action and never reaches the compile command line. |
| `define_flagfiles` | Files holding compiler `-Dname=value` arguments, one per line; a spelling of `dart_defines`, like `defines_files`. |
| `language_version` | The Dart language version. By default, in a project of a `flutter.pub` lock, the lower bound of `environment: sdk:` in `pubspec.yaml`, as `pub get` writes it. |
| `obfuscate` | Obfuscate Dart symbols in the AOT output. Pair with `split_debug_info`. Default `False`. |
| `split_debug_info` | Write debug info to a separate `<application>.<platform>-<arch>.symbols` file. Default `False`. |
| `extra_gen_snapshot_options` | Extra flags for `gen_snapshot`: only the allow-list in `flutter/private/flutter_aot_compile.bzl`. Set `analyze_size = True` on the app target to get the size JSON instead of passing `--print-instructions-sizes-to`. `--no-obfuscate` fails with `obfuscate = True` and `--no-dwarf-stack-traces` fails with `split_debug_info = True`. |
| `track_widget_creation` | Record widget creation locations for the DevTools inspector and the stock tool's hot reload. Default `True`, as in stock `flutter`; applies to debug and profile builds, never to release. |
| `tree_shake_icons` | Keep only the icon glyphs the app uses, in release and profile builds. Default `True`. |
| `link_hook_assets` | Experimental. The data assets packages' link hooks emit, each `package:<package>/<name>`. See [Link hooks](#link-hooks). |
| `minimum_os_version` | Minimum Apple deployment target, passed to `gen_snapshot` as `--macho-min-os-version`. |

**Obfuscated releases.** (See [Crash symbols for Crashlytics and Sentry](docs/crash-symbols.md) for Firebase Crashlytics and Sentry upload steps.) `obfuscate` renames Dart identifiers and forces `--strip`, so pair it with `split_debug_info` to keep the symbols for deobfuscation. `gen_snapshot` writes `<name>.<platform>-<arch>.symbols` (`debug_info` output group) and `<name>.<platform>-<arch>.obfuscation_map.json` (`obfuscation_map` output group, or read `FlutterApplicationInfo.obfuscation_map`), matching stock `flutter`'s platform-arch names (`android-arm`, `android-arm64`, `android-x64`, `linux-x64`, `linux-arm64`, `windows-x64`, `ios-arm64`, `darwin-arm64`, `darwin-x86_64`); fetch them with `bazel build :my_app --output_groups=debug_info,obfuscation_map`. For an Android, iOS, macOS, Linux, or Windows build, `<name>_symbols` of a profile or release `flutter_android_app`, `flutter_ios_app`, `flutter_macos_app`, `flutter_linux_app`, or `flutter_windows_app` (`bazel build -c opt //:app_ios_symbols`, `bazel build -c opt //:app_linux_symbols` — keep these `.symbols` and `.obfuscation_map.json` files for each release to symbolicate crash reports) holds the files of the exact configuration that ships in the bundle: the `.symbols` file of each architecture (output group `debug_info`) and the obfuscation map (output group `obfuscation_map`), with distinct `<application>.<platform>-<arch>.symbols` and `.obfuscation_map.json` names so copying them into one directory does not overwrite earlier architectures. On iOS, macOS, Linux, and Windows, `<name>_symbols` is tagged `manual` so `bazel build //...` still passes when `split_debug_info` is off, and building it without `split_debug_info` or in debug mode fails in an action explaining what to set. `extra_gen_snapshot_options` is an allow-list: only flags that read or write no file and change neither the snapshot kind, outputs, target nor debugging info. `--save-obfuscation-map` and `--save-debugging-info` fail analysis — use `obfuscate` and `split_debug_info` instead; `--print-instructions-sizes-to` fails analysis — use `analyze_size = True` instead — and `--no-strip` fails with `obfuscate`.

### Keep these files for every release

Archive all `.symbols` files and `.obfuscation_map.json` maps of a release together with their ELF `.note.gnu.build-id` or Mach-O `LC_UUID` build IDs using `flutter_symbols_archive` from `@rules_flutter//flutter:defs.bzl`:

```starlark
load("@rules_flutter//flutter:defs.bzl", "flutter_symbols_archive")

flutter_symbols_archive(
    name = "symbols",
    application = ":app_flutter",
    symbols = [
        ":app_android_symbols",
        ":app_ios_symbols",
        ":app_linux_symbols",
    ],
)
```

Build the archive in release mode (`bazel build -c opt //:symbols`) and retain the resulting `<name>.zip` artifact as long as that release is in use. The archive is deterministic (sorted entries, fixed timestamps) and contains:

- `<os>-<arch>/app.<os>-<arch>.symbols` — split Dart debug info per platform and ABI/architecture
- `<os>-<arch>/obfuscation_map.json` — identifier obfuscation map when `obfuscate = True`
- `manifest.json` — `app`, `version`, and `build_number` (resolved from `--@rules_flutter//flutter:build_name` / `build_number`, attributes, or `version_file` / `application`), plus each symbol entry's `file`, `os`, `arch`, `build_id`, `sha256`, and (when present) `obfuscation_map` and `obfuscation_map_sha256`

Two different files for the same `<os>-<arch>` fail naming both targets; byte-identical duplicates are deduplicated. Cross-OS releases (such as iOS on macOS and Android on Linux) build their own per-job archive on each host.

**Application flavors.** The `flavor` attribute selects the application flavor, defining `FLUTTER_APP_FLAVOR=<flavor>` in every compile mode (read via `appFlavor` from `package:flutter/services.dart`) and bundling the pubspec's assets as `flutter build --flavor` does (unconditional entries and matching flavor entries are kept; non-matching entries are omitted). Declare one target per flavor, and let platform app targets wrap each flavor's application target:

```starlark
flutter_application(
    name = "app_dev",
    package_name = "my_app",
    main = "lib/main.dart",
    flavor = "dev",
    deps = [":my_lib", "@deps//:flutter"],
)

flutter_application(
    name = "app_prod",
    package_name = "my_app",
    main = "lib/main.dart",
    flavor = "prod",
    deps = [":my_lib", "@deps//:flutter"],
)
```

The flavor is set by the `flavor` attribute only: declaring `FLUTTER_APP_FLAVOR` in `defines` or via `--@rules_flutter//flutter:extra_dart_defines` with a value other than `flavor` fails analysis, as does setting `FLUTTER_APP_FLAVOR` on an unflavored target, naming the target and both values. A `flavor` containing whitespace, `=`, or `,` is not a valid Dart define value and also fails analysis.

On Android the variant of `flutter_android_app` must be one of the application's flavor (`variant = "devRelease"` for `flavor = "dev"`): a variant of another flavor, or a flavored variant with an application without `flavor`, fails the build; a flavored application with a variant without flavors prints a warning. [Variants and flavors](docs/android-model.md#variants-and-flavors) says how, and has a loop that declares the targets of every flavor for Android and iOS.

`default_flavor` is the `default-flavor` of the application's `pubspec.yaml`, the flavor `flutter build` and `flutter run` build without `--flavor`. In a project of a `flutter.pub` lock whose `pubspec` is the package's own, `flutter_application` reads it from the pubspec, so nothing is written in the BUILD file (`flutter_integration_test` builds it when `flavor` is not given; `flutter_web_app` takes it as `default_flavor` and defines `FLUTTER_APP_FLAVOR`, as `flutter build web` does, without filtering assets by flavor, as stock does not); a `default_flavor` with another value fails, naming both, and `default_flavor = ""` written out builds without a flavor, which stock cannot. Elsewhere (a project outside a lock, a `pubspec` of another package) the attribute is the only source, as before. When `flavor` is unset, the application behaves exactly as if `flavor` were the `default_flavor` value; an explicit `flavor` wins, whatever `default_flavor` holds. The flavor rules above apply to the effective flavor.

**Defines from the command line.** The repeatable flag `--@rules_flutter//flutter:extra_dart_defines=KEY=VALUE` adds a define to every Dart compile: native kernel, `flutter_test`, dart2wasm, and dart2js. Each occurrence of the flag is one define, so values may contain commas. When a key is set both by the flag and by the `defines` attribute, the flag wins. Reserved defines (`dart.vm.*`, `dart.library.*`, `dart.tool.*`, `flutter.*`) are set by the build and SDK and cannot be passed.

**The SDK's version.** As `flutter build`, `flutter run` and `flutter test` do, every compile (native kernel and its debug modules, `flutter_test`, the integration tests, dart2wasm and dart2js) carries `FLUTTER_VERSION`, `FLUTTER_CHANNEL`, `FLUTTER_GIT_URL`, `FLUTTER_FRAMEWORK_REVISION`, `FLUTTER_ENGINE_REVISION` and `FLUTTER_DART_VERSION` from the toolchain, so `FlutterVersion` from `package:flutter/services.dart` reports the SDK the app was built with. A listed release reports channel `stable`, `https://github.com/flutter/flutter.git` and its tag's commit; a `local_path` SDK reports what its `bin/cache/flutter.version.json` says; a custom `flutter.version` release reports its version, engine and Dart version only. Like the stock tool, `defines`, `dart_defines` values and `extra_dart_defines` refuse these keys and `FLUTTER_ENABLED_FEATURE_FLAGS`. On Flutter 3.47 and later, the native kernel and its debug modules, `flutter_test`, dart2wasm and dart2js also carry `FLUTTER_BUILD_NAME` and `FLUTTER_BUILD_NUMBER` (`appBuildName`, `appBuildNumber`), from the `build_name` and `build_number` of the application or test; the integration tests carry the SDK's defines only. In the dev loop, pass `--dart-define` to `flutter_dev run` as to `flutter run`; for the build Bazel makes, add `--bazel-arg=--@rules_flutter//flutter:extra_dart_defines=KEY=VALUE` too.

**Defines in a debug build.** A debug build compiles Dart as kernel modules, one per library, so an edit recompiles one module. A library's constants read the environment (`package:flutter`'s `appFlavor` reads the flavor), and the compiler evaluates a constant in the library's own module, so a module compiles to other bytes under other defines. An application's dependency modules compile once without its `defines`, its flavor and its `dart_defines`, and every flavour of every application over them shares them; each compile records the keys it read. Each application then fixes the modules up for its own environment: a module whose compile read a key the application sets otherwise, or that uses a constant of such a module, compiles again with the application's environment, and every other module is copied. The app's own entry module compiles with the environment too. The linked kernel is byte for byte the one every module compiling with the environment gives: a second flavour compiles the few libraries of `package:flutter` that read the flavor (a target of their own in the generated repository, so `@deps//:flutter` used as a group of files does not hold them) and what reads a define, not the whole closure. `--@rules_flutter//flutter:share_flavour_modules=false` makes the environment the configuration of the dependency modules again, so each flavour compiles every module. An application with a version (Flutter 3.47 and later) is fixed up for it in the same way: what reads the version compiles again, the rest is copied. With a local Flutter SDK, or a version registered with `flutter.version`, whose `package:flutter` cannot be divided so, all of it compiles again for every flavor and version, and a warning says so. Everything else below an application's `deps` is shared by every flavour: native code, plugins, assets and the layering check do not read the defines. The iOS, iOS simulator and macOS builds of one application share every module: on an Apple platform the modules compile for the host platform, since their kernel is the same on each. A `flutter_test` and a `flutter_kernel_target` with `defines` compile their modules with them, as their configuration. Native code (a plugin's `native_deps`, its platform libraries, code and native assets) keeps one configuration whatever the defines. The build tools (the module compiler, the kernel linker, the asset tool, any `dart_binary` built as a tool) are built once whatever the defines. Other rule sets' tools in the closure, such as a `genrule`'s, are built once per set of defines unless your `.bazelrc` has `common --incompatible_exclude_starlark_flags_from_exec_config` (rules_dart's `dart/consumer.bazelrc` carries it). A define value may hold a comma: a module takes it whole.

**A `select()` on the platform in a debug build.** The modules of a debug Android, iOS or macOS application compile for the machine that builds, so tests and the applications of every platform share them. A Dart library below the application whose `srcs`, `deps`, package name, `language_version` or `env_keys` are a `select()` on the platform (or on the compilation mode, or below `flutter_ios_simulator_debug_app` or `flutter_ios_device_debug_app` on `ios_multi_cpus`) would then be another library than in the release, so the first build prints a warning that names the application, the library and what differs: the application holds the code for the machine that builds, and may be wrong if it uses it. The build goes on, because Bazel sees names and not imports: with a file that only one branch has and nobody imports, the application is right. To compile the modules for the application's own platform, put `common --@rules_flutter//flutter:share_platform_modules=false` into `.bazelrc`. Each platform and ABI then compiles its own modules, apart from the tests' too; tests do not change with the setting. A library with a `select()` that has no branch for the machine that builds, or with a `target_compatible_with` of the phone alone, fails a debug build of the application with an error of Bazel's own ("incompatible", "doesn't match"), and needs the same setting. For an application for the machine that builds (Linux, Windows) the warning comes only for a `select()` on the compilation mode, with `-c dbg`: the modules always compile in `fastbuild`. Generated code is checked in part: a rule that generates Dart code, or is not one of ours and hands on a library, and is given other attributes for the application's platform, by a `select()` or by `$(TARGET_CPU)` or `$(COMPILATION_MODE)`, gives the same warning, although the code can still be the same. Bazel prints one warning for each application, when it analyses it, and not again in the builds after it. A rule that reads the platform itself, in its implementation or its toolchain, and writes other code into a file of the same name is not found: use the setting. The sources of the application itself, native code, plugins and assets always are those of its own platform, and a profile or release build has one platform for everything.

**Defines files and `dart_defines`.** A `dart_defines` target holds Dart environment defines from `.json` and `.env` files (`srcs`), files of already-spelled `-Dname=value` lines (`flagfiles`) and `KEY=VALUE` strings (`values`, which win over the files). It parses them once per configuration, and the compile reads its output, so the values never appear on the command line or in `bazel aquery`. Applications that name the same `dart_defines` target share their debug modules:

```starlark
load("@rules_flutter//flutter:defs.bzl", "dart_defines", "flutter_application")

dart_defines(
    name = "dev_defines",
    srcs = ["config/dev.json"],
)

flutter_application(
    name = "app_dev",
    package_name = "my_app",
    main = "lib/main.dart",
    dart_defines = ":dev_defines",
    flavor = "dev",
    deps = [":my_lib", "@deps//:flutter"],
)
```

`flutter_application(defines_files = [...], define_flagfiles = [...])` is a spelling of the same thing: the macro declares a `dart_defines` target named `<name>_dart_defines` from them. Two applications spelled this way do not share modules, because each names its own target; name one `dart_defines` target where applications share their defines. A `.json` file must define a top-level object whose values are strings, numbers, or booleans:

```json
{
  "API_URL": "https://api.example.com",
  "ENABLE_LOGGING": true,
  "TIMEOUT_SECS": 30
}
```

A `.env` file defines one `KEY=VALUE` per line (blank lines and lines starting with `#` are ignored, and values are trimmed). Following `flutter --dart-define-from-file`, one pair of outer `"..."`, `'...'`, or `` `...` `` quotes is stripped, a ` # comment` is stripped after a quoted value or a one-word unquoted value (a `#` after an unquoted value containing spaces is kept, e.g. `A=hello world # c` produces `hello world # c`), backslash escapes are not processed (`"a\"b"` produces `a\"b`), and `"""` multiline blocks are rejected:

```env
# Environment configuration
API_URL=https://api.example.com
DEBUG=false
```

Precedence, lowest to highest: the `dart_defines` target (its files, then its `values`), then `defines`, then the flavor, then `--@rules_flutter//flutter:extra_dart_defines`. A key set by a higher-precedence source overrides matching keys from the files. A key may appear in only one file of one `dart_defines` target.

### flutter_test

Compiles and runs widget and unit tests on the Dart VM with Flutter's test engine. Assertions are enabled.

```starlark
flutter_test(
    name = "widget_test",
    package_name = "my_app",
    main = "test/widget_test.dart",
    srcs = glob(["lib/**/*.dart"]),
    deps = ["@deps//:flutter", "@deps//:flutter_test"],
)
```

It takes the compile attributes of `flutter_application` (`main`, `srcs`, `deps`, `defines`, `package_name`, `language_version`, `track_widget_creation`; `package_name` defaults to the pubspec's name in a project of a `flutter.pub` lock, as there, and is required elsewhere; `track_widget_creation` defaults to `True` here too: the test compiles with `--track-widget-creation`, as in stock `flutter test`, and shares its compiled modules with debug `flutter_application` targets; [the way back](#build-modes)), its bundle attributes (`pubspec`, `pubspec_srcs`, `pub_packages`, `asset_transformers`, `build_name`, `build_number`), and `test_assets`, plus the usual `data` and `env`. Unlike `flutter_application`, it takes `pubspec` only when you set it; without one, the test's bundle holds only what the packages of its `deps` contribute. Values in `env` are literal; there is no `$(location)` expansion.

See [Testing your Flutter app](docs/testing-your-app.md) for the `flutter test` option mapping and tested recipes for alchemist, mocktail, leak tracking, accessibility guidelines, and headless-Chrome widget tests in `e2e/test_libs`.

**The app's version (a known difference from `flutter test`).** On Flutter 3.47 and later, a `flutter_test` defines `FLUTTER_BUILD_NAME` and `FLUTTER_BUILD_NUMBER` from its `build_name` and `build_number`, else its pubspec's `version`, as `flutter test` does (the flags `--@rules_flutter//flutter:build_name` and `build_number` do not reach a test, and `flutter test` takes no `--build-name` either). Only the test's own code sees them: `String.fromEnvironment('FLUTTER_BUILD_NAME')` in the test works, but `appBuildName` and `appBuildNumber` from `package:flutter/services.dart` are `null` in a `flutter_test`, unlike under `flutter test`. They are constants of the few libraries of `package:flutter` that read the version. Those have a module of their own, which every test shares and which is compiled once, without them, so a version change does not recompile it for every test.

`enable_impeller = True` renders with Impeller in `flutter_tester`, as `flutter test --enable-impeller` does, instead of software Skia. A test that draws a shader SkSL cannot compile needs it, and so does a golden meant to match an Impeller device. Shaders are compiled for `flutter_tester` either way, as `flutter test` compiles them.

**Layering check.** A `flutter_test` is layering-checked as rules_dart's `dart_test` is: its `main`, its `srcs` and every first-party library below it may import only packages that their own direct `deps` provide (the test's own `package_name` counts as provided for its `srcs`). A test that imports a package only some dep depends on fails to build, naming the target, the file and the package; declare the target that provides the package in `deps`. The generated bootstrap is not checked. The check runs when the test builds, as a validation. It is on by default; the feature `dart_layering_check` turns it off, per package (`package(features = ["-dart_layering_check"])`) or per build (`--features=-dart_layering_check`). Every Flutter program rule is checked, and `dart_layering_check` is the one opt-out. The checked rules are: `flutter_test`, `flutter_application` (so the android, ios, linux, macos and windows rules that build one) and `flutter_web_bundle` (so `flutter_web_app`), the web, Linux, Android and iOS `flutter_integration_test` and `flutter_drive_test` with a `.dart` driver. An application or web bundle is checked the same way, over its `main`, `srcs` and the first-party libraries below; the generated web wrapper is not checked. An integration test is checked over its entry, `srcs` and `app_srcs` against its direct `deps`, and its `package_name` (default: the target name) counts as provided; a drive test checks its `.dart` driver and `srcs`. The generated bootstraps and the Android helper app are not checked, and the one application built with the feature off is the application that `flutter_integration_test` builds for iOS around its generated bootstrap, which imports packages by design. `dart:mirrors` is refused in every Flutter program and in every library below it, every other `dart:` library passes, and a library named in `--@rules_dart//dart:refused_dart_libraries` is refused in addition to it.

Bazel's test protocol applies, as it does to `dart_test`:

- **Time.** The target's `size` or `timeout` replaces `package:test`'s 30-second default, so a test with no `timeout:` of its own runs as long as Bazel lets the target run. A `timeout:` written on a test still applies, and `Timeout.factor` scales Bazel's limit.
- **`--test_filter`.** A regular expression matched against each test's full name, group names included, like `flutter test --name`. A target the filter matches nothing in passes, so `bazel test //... --test_filter=x` runs only what it names.
- **Order and seed.** Cases run in declaration order unless `--test_arg=--test-randomize-ordering-seed=1` (or `=random`, or another non-negative integer) asks for an order derived from the seed. The runner prints the resolved seed so a failure repeats with the printed `--test_arg=--test-randomize-ordering-seed=<seed>`; a bare flag, a negative or non-integer value, or a repeated flag fails the run. `shard_count` splits the suite's tests into contiguous shares, one per shard.
- **Tags.** `include_tags` runs only tests matching every one of these `package:test` tag selectors (library, group or test level), as `flutter test --tags` intersects them; each entry is a boolean selector (`a && b`, `a || b`, `!a`, parentheses), and several entries — or comma-separated values in one entry — all have to match. `exclude_tags` skips tests matching any of them, as `flutter test --exclude-tags` unions them, and wins over `include_tags`. An attribute selection that matches no test fails the target, so a misspelled tag is a failure rather than an empty pass; a `--test_env=FLUTTER_TEST_TAGS=...` (or `FLUTTER_TEST_EXCLUDE_TAGS`) selection that matches nothing still passes with a note. A `--test_env=...` value at run time overrides the attribute. A `@Tags` on the test entrypoint itself is extracted at build time and always honoured, reaching every test through the suite's root group; a `@Tags` on a file the entrypoint imports stays invisible, as under `flutter test`.
- **Results.** Each case is reported in the `test.xml` Bazel collects, so CI shows cases rather than one pass or fail per target.
- **`retry:`.** A case declared with `retry: 2` runs up to three times when it fails; the log shows `attempt 2 of 3` for each retry, the last attempt's result is reported once in `test.xml`, and output from failed attempts stays in the log. With `--update-goldens` a case runs once only.
- **`dart_test.yaml`.** `dart_test_yaml` is `"report"` (default) or `"apply"`. The file is read from the directory of the test's `pubspec` when that is in the test's Bazel package (the package directory without one). `"report"` leaves results unchanged and prints the tests its `skip` and `retry` would change, naming the attribute. `"apply"` uses these keys, at the top level and below `tags:<name>`:

  - `skip`: `true` or the reason string to skip matching tests; `"apply"` prints each test the skip left out, with the reason.
  - `timeout`: `2x` multiplies the case's time limit; a duration (`30s`, `1m 30s`) or `none` replaces it. Bazel's timeout for the target remains the upper limit.
  - `retry`: a non-negative integer number of retries for failed matching tests.
  - `add_tags`: a list of tag names added to matching tests or to the suite.

  All other keys (`include`, `platforms`, `concurrency`, `reporter`, `test_on`, ...) print one warning per run and have no effect. A boolean selector used as a `tags:` key (such as `"chrome || slow"`) prints a warning and is ignored for now.

  ```starlark
  flutter_test(
      name = "home_test",
      main = "test/home_test.dart",
      dart_test_yaml = "apply",
      deps = ["@deps//:flutter_test"],
  )
  ```

#### Files a test reads

`flutter test` runs a test in the project's directory with the whole project readable, so a test opens `File('test/fixtures/user.json')` or compares against `goldens/x.png` by a path relative to it. Under Bazel a test sees only its inputs, which is what makes a cached pass mean something, so:

- **Files under `test/` are `data` by default.** For a `flutter_test` in the Bazel package of a project the `flutter` extension knows (the directory of a `flutter.pub` lock, a member of its pub workspace, or one of its `path:` packages), every file under the project's `test/` that is not Dart source and not hidden, and is in that package, is `data` of the test with nothing in the BUILD file: JSON fixtures, goldens, text files. A directory of `test/` holding a BUILD file is a package of its own and is left out, and so are `failures/` directories (where stock writes golden diffs). The cost: every test of the package depends on every fixture, so editing one fixture reruns all of the package's tests; adding or removing a file under `test/` loads that package's BUILD file again, and no other. `test_data = False` on a `flutter_test` leaves the fixtures out of its `data` (what it names in `data` stays; `flutter_test_config.dart` still joins `srcs`), so a fixture edit reruns only the tests that name it.
- **Other project files go in `data`.** A test that reads the Android manifest, an `.arb` file or anything else outside `test/` names it:

  ```starlark
  flutter_test(
      name = "manifest_test",
      main = "test/manifest_test.dart",
      data = ["android/app/src/main/AndroidManifest.xml"],
      deps = ["@deps//:flutter_test"],
  )
  ```

  Forget it and the test fails as the Dart VM reports a missing file, `PathNotFoundException: Cannot open file, path = 'android/app/src/main/AndroidManifest.xml'`; the runner does not add a hint, since it would have to read the test's output to know.
- **A file whose name cannot be a label is not.** A name may hold a space or any non-ASCII letter (`test/fixtures/über sicht.json` is `data` like any other), but a Bazel label cannot hold `:`, `\` or a control character. `glob` returns such a file anyway and the whole package then fails to load (`invalid label`), so the default leaves it out instead and the package's tests fail at analysis with one error naming every such file. Rename them, or move them into a directory with a BUILD file of its own.

The test runs in its project's directory, as under `flutter test`: the directory of its `pubspec` (its Bazel package's without one), in runfiles. So these paths, and `File('pubspec.yaml')`, resolve as under `flutter test` for a project in a subdirectory of the workspace too. The runner hands `flutter_tester` absolute paths, goldens are read relative to the test file, and coverage reports name sources by their URIs, so none of them depends on that directory.

The `flutter_test_config.dart` that `flutter test` wraps a test in, the one in the test's directory or the nearest above it up to the project's directory, wraps it here too: for a test in a project's package the macro adds it to `srcs` when `srcs` names none, and its `testExecutable` runs around the test's `main`. What it imports goes in `srcs`; a file it imports that is not there fails the compile, naming that file.

Assets load as under `flutter test`: the runner gives `flutter_tester` the `UNIT_TEST_ASSETS` and `APP_NAME` that `flutter test` gives it, so `package:flutter_test` answers an asset load from the test's bundle at once, and an SVG or image a widget loads is there by the next frame.

Tests are declared in the project's own package, the BUILD file beside its `pubspec.yaml`: a test in a BUILD file below it, such as `test/BUILD.bazel`, gets none of these defaults.

A pure-Dart package of the workspace (no Flutter SDK dependency), tested with rules_dart's `dart_test`, gets the same defaults from rules_dart, whose macros read rules_dart's own index of projects rather than the `flutter` extension's. Name the `flutter.pub` lock to it in `MODULE.bazel`; the tag declares no hub and fetches nothing:

```starlark
pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")
pub.project(lock = "//:pubspec.lock")
```

Without it, such a test would run outside its package's directory, without its fixtures and at the default language version, so the `flutter` extension fails instead when a pure-Dart project of a root `flutter.pub` lock has a `test/` directory and rules_dart's index lacks it, printing those two lines for that lock.

#### Golden files

Goldens under the project's `test/` are `data` by default (above). A golden elsewhere, or in a package the extension does not know, must be listed in `data`, or the test cannot see it:

```starlark
flutter_test(
    name = "widget_test",
    main = "test/widget_test.dart",
    data = glob(["goldens/**"]),
    deps = ["@deps//:flutter", "@deps//:flutter_test"],
)
```

This is the first thing to check when a golden fails, because the failure message does not say it. The comparator reads goldens from runfiles, so a PNG in the source tree that is not an input of the test is invisible to it, and it fails with `Could not be compared against non-existent file`, the same message you get when the file really is absent. If you can see the file on disk and the test says it does not exist, it is almost certainly undeclared. Making declared inputs the only inputs is what keeps a cached pass meaningful.

Otherwise `matchesGoldenFile('goldens/x.png')` means what it means under `flutter test`: the golden is read from `goldens/x.png` next to the test's `main`, and a mismatch reports the pixel difference the same way. When a comparison fails, the four diff images (`masterImage`, `testImage`, `isolatedDiff`, `maskedDiff`) are written under `bazel-testlogs/<pkg>/<target>/test.outputs/failures/`, and the default comparator's failure message names the path. Upstream writes them beside the test, which under Bazel would be inside the sandbox and gone before you could open them.

To regenerate goldens, use upstream's flag under `bazel run`:

```sh
bazel run //:widget_test -- --update-goldens
```

That writes the PNGs into the source tree next to the test and names each one. The same flag under `bazel test` exits with code 64, because a test action cannot write to the source tree and a golden regenerated into the sandbox would report success while changing nothing. To update the goldens of many targets in one run:

```sh
bazel run @rules_flutter//tools/update_goldens -- //app/... //widgets/...
```

With no pattern it selects `//...`. The command queries `flutter_test` and `flutter_prebuilt_test` targets under the patterns, skips targets tagged `no-golden-update`, builds the selected targets together in one `bazel build`, and runs each with `--update-goldens` in turn. It selects a test when its `data` has a `.png` file or its sources contain `matchesGoldenFile`, and prints how many targets it left out; `--all` includes the others, such as tests using another golden helper. At the end it prints the changed `.png` files from `git status` when the workspace is a git repository and the targets that failed, exiting with 1 when one failed. Pass `--bazel-arg=<arg>` (repeatable) to give an argument to every Bazel command (for example `--bazel-arg=--config=ci`); `BAZEL` chooses the Bazel binary. Golden images depend on the host, so run the command on the same operating system as the CI that checks them.

A custom comparator, such as a small tolerance comparator, regenerates into the source tree too. In update mode the installed comparator is rooted at the test file in the source tree instead of runfiles, so a comparator that takes its `basedir` from the existing `goldenFileComparator` writes beside the test:

```dart
class _ToleranceComparator extends LocalFileComparator {
  _ToleranceComparator(super.testFile);

  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async {
    final ComparisonResult result = await GoldenFileComparator.compareLists(
      imageBytes,
      await getGoldenBytes(golden),
    );
    if (result.passed || result.diffPercent <= 0.01) {
      result.dispose();
      return true;
    }
    final String error = await generateFailureOutput(result, golden, basedir);
    result.dispose();
    throw FlutterError(error);
  }
}

void main() {
  setUp(() {
    final LocalFileComparator current =
        goldenFileComparator as LocalFileComparator;
    goldenFileComparator = _ToleranceComparator(
      current.basedir.resolve('widget_test.dart'),
    );
  });
  // tests
}
```

If the active comparator is not a `LocalFileComparator`, or its `basedir` is not below the source tree, update mode prints the comparator's class and where it writes, once, and points at the existing `basedir`, instead of passing silently while writing into runfiles.

One limit comes from Flutter rather than from these rules:

- **Goldens are host-specific.** Font rendering and antialiasing differ between operating systems, so a PNG generated on macOS may not match on Linux or Windows. Regenerate on the platform that checks them, or keep per-OS golden directories.

#### Coverage

`bazel coverage` collects line and function coverage for `flutter_test` targets as LCOV with workspace-relative `SF:` paths (`app/lib/main.dart`, or `bazel-out/<cfg>/bin/...` for generated `.dart` files), matching `dart_test` so combined LCOV reports across Dart and Flutter tests merge cleanly. Function records (`FN`, `FNDA`, `FNF`, `FNH`) are always written, with `FNDA:0` for a function that never ran. Branch records (`BRDA`, `BRF`, `BRH`) are written with `--@rules_flutter//flutter:branch_coverage`:

Collection obeys Bazel's `--instrumentation_filter` (which excludes external `flutter.pub` packages by default) and `--instrument_test_targets` (`false` by default, so library `deps` are measured rather than the test entrypoint itself). The test's own `srcs` stay uncounted unless `--instrument_test_targets=true` is passed:

```sh
bazel coverage --combined_report=lcov --instrumentation_filter='^//app[/:]' //app/...
genhtml bazel-out/_coverage/_coverage_report.dat -o coverage_html
```

With branches:

```sh
bazel coverage --@rules_flutter//flutter:branch_coverage --combined_report=lcov //...
```

Matching `flutter test --coverage` and `package:coverage`, `// coverage:ignore-line`, `// coverage:ignore-start` / `// coverage:ignore-end`, and `// coverage:ignore-file` directives are honoured by default, and unbalanced `ignore-start` / `ignore-end` directives fail coverage collection. Because `flutter_prebuilt_test` has no `deps` or `srcs` attributes, it continues to emit the VM's script URIs rather than workspace paths.

After an edit, `bazel coverage` runs the tests that `bazel test` would, and those that cover a file whose ignored lines changed. The build hands a test the ignored lines of its sources, in `<name>.coverage_ignores.json`, and not the sources: code under test that opens a `.dart` file needs it in `data`, as under `bazel test`.

#### Debugging a test

Start a test under `bazel run` with `--debug`. It starts `flutter_tester` with the VM service, pauses before the test runs, prints the address IDEs read, and turns off all time limits:

```sh
bazel run //:widget_test -- --debug
```

The runner prints one line such as:

```text
The Dart VM service is listening on http://127.0.0.1:52345/AbC=/
```

`--debug` waits for a person, so `bazel test --test_arg=--debug` fails at once with `--debug waits for a person; use bazel run`. It can be combined with `--update-goldens`, and a sharded target runs all its cases. Press Ctrl+C to stop the run; `flutter_tester` ends with it.

In VS Code, add an attach configuration to `.vscode/launch.json` and paste the printed URI as `vmServiceUri`:

```json
{
  "name": "Bazel test (debug)",
  "type": "dart",
  "request": "attach",
  "vmServiceUri": "http://127.0.0.1:52345/AbC=/"
}
```

Set breakpoints in `lib/` or the test file, start the configuration, and resume when the debugger attaches. In IntelliJ and Android Studio, choose **Run -> Attach to Process** (or **Attach to Dart VM**) and enter the same URI in the Dart VM Service field, set breakpoints, then resume the isolate.

The debugger reads the source of a package from the test's kernel, which holds only the test's own files: a frame in one of your packages or one from pub shows an empty document, with the right file and line in the stack. In a test that tracks widget creation (the default), this puts the source in (experimental):

```sh
bazel run //:widget_test --@rules_flutter//flutter:embed_test_sources -- --debug
```

A frame in `package:flutter` stays empty on Linux and macOS with it too, as the test starts from a snapshot.

Do not set `DART_VM_OPTIONS`: the Flutter test VM reads it and fails with `Unrecognized flags: ...` instead of starting the test. Use `--debug` instead.

The Dart CPU profiler is on only with `--debug` and in `bazel coverage`. On Flutter before 3.50, a test that calls `NativeRuntime.streamTimelineTo` with the Perfetto recorder can therefore crash `flutter_tester` when an isolate ends while it streams. Pass `enableProfiler: true` to that call.

#### Modular compilation and the test action's cache key

Each library in a `flutter_test` closure is compiled once into its own outline kernel (a separate, action-cached build action), and the test action links the entry module against those outlines and runs the resulting kernel under `flutter_tester`. Editing one library therefore recompiles only that library's outline plus the link — other libraries' outlines are reused. Adding a file to a library compiles no test again in most cases; in a library of fewer than 16 sources, a new file that declares a public name still compiles its dependents again.

On Linux and macOS, the shared `flutter_test` framework base (`platform_strong.dill` + `flutter_test.flutter_base.dill`) is also loaded and compiled once per configuration into a deterministic snapshot via `gen_snapshot`, so `flutter_tester` starts from the [loaded framework, on Linux compiled too](#compiled-framework-snapshot), instead of concatenating and loading it on every test run. Pass `--@rules_flutter//flutter:test_snapshot=false` to disable snapshotting and fall back to concatenating the base `.dill` at test time (Windows always uses the base `.dill` fallback).

**Shared test part.** When many tests depend on a package whose files import each other, the program of every test holds the same large part of it. On by default (needs `ai_rules_dart` 1.9.0 or later), that part of a library with 64 or more sources is written once, and a test that uses it has a small program of its own and a link to the part. The runner joins the test's program and the part (and the framework's base where no snapshot is used) before each run, writing them to its temporary folder. With 200 tests on a package of 1,000 files, an edit in it wrote 22 MB instead of 3 GB. With a disk or remote cache, Bazel sometimes stores that link as a full copy of the part ([#1955](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1955)); this costs disk space, never results, and `--noremote_cache_async` prevents it at the price that every step waits for its upload. Set `common --@rules_flutter//flutter:flutter_test_part=false` in `.bazelrc` to turn it off, and remove `common --@rules_dart//dart:shared_test_part` if it is there: that older, experimental flag (off by default) turns the part on for `dart_test` and `flutter_test`, whatever the newer flags say. It does not apply (a test keeps its whole program) on Windows, with `--@rules_flutter//flutter:embed_test_sources` in a test that tracks widget creation (a part holds no source text), when it does not reach the shared files, and when no library in its dependency chain has a part (a test with `defines` of its own gets none that depends on them; `package:test` and `package:flutter_test`'s base packages do not pass a part on; a direct dependency's part wins over any inherited part, even a larger one). A test that does not use the large package's shared files waits for its part without gain. A `flutter_test`'s `test_kernel` output group is always a whole program (made by a second link action that runs only when someone asks for that group), and `test_part` is empty so existing `flutter_prebuilt_test(part = [...])` targets keep working.

#### Grouping tests with `flutter_test_group` (experimental)

`flutter_test_group(name, tests = [...])` runs several `flutter_test` targets in one `flutter_tester` process on Linux and macOS (Windows is refused; set `target_compatible_with` on the group to leave it out there), so the framework snapshot is read once per group instead of once per file. Each member `flutter_test` target keeps its own actions, runfiles, and env unchanged for single-file runs, `--debug`, `bazel coverage`, and `--update-goldens` (every `flutter_test` does carry the lazy `FlutterTestSuiteInfo` provider, which holds no `Target` objects). The group compiles members' own sources as small modules with outlines under the group's name — members that share a source file (test helpers, or one member's `main` in another member's `srcs`) are compiled together in one module, while unrelated members keep their own — plus one small generated entry module linked with the shared test part.

- **Speed** (hosted machines, seconds after an edit in the large package that reruns all tests, medians of runs [51870052603](https://github.com/SimpleSoftwareOrg/ai_rules_dart/actions/runs/51870052603) and [51880173589](https://github.com/SimpleSoftwareOrg/ai_rules_dart/actions/runs/51880173589)):
  - Linux (4 cores, 250 widget tests, 2,000 files, three machines): single 29.1, 37.6 and 34.4 s; groups of 10: 10.4, 13.3 and 11.6 s; groups of 20: 9.1, 12.3 and 10.7 s.
  - macOS (3 cores, 100 tests, 1,000 files, two machines): single 47.5 and 48.1 s; groups of 10: 12.1 and 13.4 s; groups of 20: 11.2 and 11.6 s.
- **One group per module.** Put the tests of one module in one group and tag them `manual`; without the tag `bazel test //...` runs every file twice, alone and in the group:

  ```starlark
  load("@rules_flutter//flutter:defs.bzl", "flutter_test", "flutter_test_group")

  [flutter_test(
      name = name,
      size = "small",
      package_name = "my_module",
      main = "test/%s.dart" % name,
      tags = ["manual"],
      deps = [":my_module", "@deps//:flutter", "@deps//:flutter_test"],
  ) for name in ["a_test", "b_test"]]

  flutter_test_group(
      name = "all_tests",
      size = "medium",
      tests = [":a_test", ":b_test"],
  )
  ```

  An edit in the module's `lib/` reruns most of its tests anyway. An edit of one test file reruns the whole group, so a group with files from several modules is slower when an edit touches only a few of them.
- **What `manual` costs.** `//...` no longer matches the members.
  - Name a member to run it alone. A group refuses `--debug` and `--update-goldens` and names its members:

    ```sh
    bazel test //my_module:a_test
    bazel run //my_module:a_test -- --debug
    bazel run //my_module:a_test -- --update-goldens
    ```

  - A new `flutter_test` tagged `manual` runs nowhere until you add it to a group.
  - `dart_analyze` and `dart_format` of rules_dart 1.13.0 and older do not check `manual` members, and nothing says so: list them in a `dart_analysis_test` (from `@rules_dart//dart:defs.bzl`) there. Newer versions of rules_dart check them through the group. rules_flutter has version numbers of its own.
  - `bazel coverage //...` stops with an error at the first group. Give it all tests except the groups, and the tests in the groups. The flag skips tests for other platforms, as `//...` does:

    ```sh
    bazel coverage --skip_incompatible_explicit_targets $(bazel query 'let groups = kind("^flutter_group_test rule$", //...) in
        tests(//...) except attr(tags, manual, //...) except $groups + labels(tests, $groups)')
    ```
- **A test in a group can pass although it fails alone.** It may use what an earlier file left behind. You find this only when you run each test alone, so do not use groups without such a run. Run this every night; then you learn of such a failure within a day:

  ```sh
  bazel test $(bazel query 'labels(tests, kind("^flutter_group_test rule$", //...))')
  ```

  Take a test that fails there out of its group and remove its `manual` tag until it is repaired. A test that fails in the group and passes alone also depends on what another file does. **Limits**, below, lists what passes from file to file.

  Before you make a group, compare it with its tests alone. `compare_test_groups` fails when a test has another result in the group:

  ```sh
  bazel test --keep_going --build_event_json_file=events.json //my_module:all_tests //my_module:a_test //my_module:b_test
  bazel run @rules_flutter//tools/compare_test_groups -- events.json --known=known.yaml
  ```

  `known.yaml` is optional and lists the tests you accept, by file and name, with a reason; `--help` shows its form.
- **Order:** the files run in the order of `tests`, which buildifier sorts. With `--test-randomize-ordering-seed=<seed>`, both the order of the files and the order of tests and groups inside each file are shuffled (same seed gives the same order). Tests that need another order depend on each other: repair them or keep them apart.
- **What is reset between files:**
  - `goldenFileComparator` (re-rooted per file with per-file `failures/<path>/` subdirs when neither `flutter_test_config.dart` nor the file's `main()` replaces it; a comparator set by `flutter_test_config.dart` is restored between files, and a comparator set by a file's `main()` wins for that file without leaking to later files)
  - `autoUpdateGoldenFiles` (cleared to `false`)
  - `Directory.current` (restored to its startup directory)
  - `HttpOverrides.global` (restored to its value after `flutter_test_config.dart`, or to the binding's, which answers 400. A `main()` that changes it is refused by name: set it in `setUpAll` or leave the file out of the group. Overrides set in `setUpAll` or in a test stay scoped to that file; this cannot restore a zone-scoped `HttpOverrides` if one was active at startup)
  - `TestWidgetsFlutterBinding` state when already initialized: `debugPrint` (restored to `b.debugPrintOverride`), `debugDisableShadows` (restored to `b.disableShadows`), `b.reset()`, `b.platformDispatcher.clearAllTestValues()`, each view's `reset()`, `b.setSurfaceSize(null)` (via `b.runTest(...)` in `_resetBetweenFiles`, followed by `b.postTest()` and updating each `RenderView`'s configuration), `b.resetEpoch()`, `PaintingBinding.instance.imageCache.clear()`, `clearLiveImages()`, `maximumSize`, and `maximumSizeBytes` (captured after the binding first exists), `b.resetFirstFrameSent()` (for `AutomatedTestWidgetsFlutterBinding`), `b.resetGestureBinding()`, and `b.testTextInput.reset()`
  - `timeDilation` (`1.0`)
  - `FlutterError.onError` and `ErrorWidget.builder` (captured lazily after all `main()`s run so `WidgetInspectorService` updates `FlutterError.presentError` first, then restored between files)
  - The debug globals that `debugAssertAll*VarsUnset` checks, and one more: `debugDefaultTargetPlatformOverride`, `debugBrightnessOverride`, `debugDoublePrecision`, `debugPrintGestureArenaDiagnostics`, `debugPrintHitTestResults`, `debugPrintRecognizerCallbacksTrace`, `debugPrintResamplingMargin`, `debugInvertOversizedImages`, `debugNetworkImageHttpClientProvider`, `debugOnPaintImage`, `debugCheckIntrinsicSizes`, `debugDisableClipLayers`, `debugDisableOpacityLayers`, `debugDisablePhysicalShapeLayers`, `debugOnProfilePaint`, `debugPaintBaselinesEnabled`, `debugPaintLayerBordersEnabled`, `debugPaintPointersEnabled`, `debugPaintSizeEnabled`, `debugPaintTextLayoutBoxes`, `debugPrintLayouts`, `debugPrintMarkNeedsLayoutStacks`, `debugPrintMarkNeedsPaintStacks`, `debugProfileLayoutsEnabled`, `debugProfilePaintsEnabled`, `debugRepaintRainbowEnabled`, `debugRepaintTextRainbowEnabled`, `debugHighlightDeprecatedWidgets`, `debugPrintBuildScope`, `debugPrintGlobalKeyedWidgetLifecycle`, `debugPrintRebuildDirtyWidgets`, `debugPrintScheduleBuildForStacks`, `debugProfileBuildsEnabled`, `debugProfileBuildsEnabledUserWidgets`, `debugOnRebuildDirtyWidget`, `debugPrintBeginFrameBanner`, `debugPrintEndFrameBanner`, `debugPrintScheduleFrameStacks`, `debugKeyEventSimulatorTransitModeOverride`, and `debugPrintKeyboardEvents`
- **Limits.** All files of a group run in one process, so some things pass from file to file.
  - Refused, naming the file:
    - A file that loads a font in `main()`, a test, `setUp` or `setUpAll`, awaited or not: Flutter cannot unload it. Load it in `flutter_test_config.dart` before `testMain()`.
    - A file that creates a widget binding in a test, `setUp` or `setUpAll`, when no `main()` and no `flutter_test_config.dart` creates one. Make `TestWidgetsFlutterBinding.ensureInitialized();` the first line of its `main()`.
    - A file whose `main()` creates a binding of another class than `AutomatedTestWidgetsFlutterBinding`, most often with `WidgetsFlutterBinding.ensureInitialized()`. Make `TestWidgetsFlutterBinding.ensureInitialized();` the first line of `main()` in every such file. If it needs a class of its own, create that in `flutter_test_config.dart`.
    - A file that sets `HttpOverrides.global` in `main()`. Set it in `setUpAll`.
    - A file whose `main()` waits (`await`) before its first `test()`: the group fails with `Can't call test() once tests have begun running`. Wait in `setUpAll`.
  - Not noticed, so a test can pass in the group and fail alone:
    - That a file never creates the widget binding it needs. All `main()` functions run before the first test, so a binding that one of them creates is there for every file, and `HttpClient` answers 400 everywhere. Keep plain tests and widget tests in separate groups. In a group of widget files, one that uses services before its first `testWidgets` fails only if it is the first file.
    - Mock handlers of `TestDefaultBinaryMessenger`.
    - `PlatformDispatcher.onError`, and a handle of `ensureSemantics()` that a test does not dispose.
    - Static fields, singletons, service locators, `dart:developer` extensions, and caches of the framework.
    - Timers, streams and ports that a test leaves open, and a zone's own `HttpOverrides`.
- **Compatibility and reporting:** members must agree on project directory (`pubspec`), `test_assets` / `flutter_assets` (refusal says what differs and how to align or split them), `defines`, `track_widget_creation`, `enable_impeller`, `env`, `env_inherit`, `include_tags`, `exclude_tags`, `dart_test.yaml`, `flutter_test_config.dart`, `package:flutter_test` dependency, and the language version (`language_version`, or that of a library of the same package): all state the same one, or none does. Members compiled together because they share source files see each other's `srcs`, so a file missing from one member's `srcs` shows only when that member is built alone. Members with `code_assets`, `args`, or `shard_count > 1` are refused by name. Members with `target_compatible_with` in the same package (`:name`, `name`, `//pkg:name`, `@//pkg:name`, `@@//pkg:name`, `//:name`, `@//:name`, `@@//:name`) are refused by name while loading; members from other packages cannot be seen while loading and instead mark the whole group incompatible. Like a single `flutter_test`, only file-level `@Tags` is extracted at build time; file-level `@Skip`, `@Timeout`, `@Retry`, `@TestOn`, and `@OnPlatform` are ignored in both single and grouped tests. `test.xml` emits one `<testsuite>` per file (with skipped tests, skipped groups, and all-skipped files counted as skipped, and late errors filed under the file whose test caused them; a late error of the last file after its last test is printed and not counted, as with a single `flutter_test`), `--test_filter` matches test names without the file-path group prefix (as in `dart_test_group`), a normal failure or failing `setUpAll` does not stop later files (and a failing `setUpAll` counts the file as run), and `exit(0)`, `exit(1)`, crashes, hangs, and files without tests fail the group while naming every member without a result.

A test action re-runs only when its cache key changes. The key is the test kernel plus the `flutter_base_snapshot` directory (or base `.dill` fallback) plus the `flutter_assets/` tree plus the runner binary plus the test env: editing a library that no test links, touching an asset no test bundles, or changing an unrelated target leaves a passing test cached.

#### Compiled framework snapshot

On Linux and macOS a `flutter_test` starts from a snapshot of the framework. `//flutter:test_snapshot_kind` says what it holds:

- `auto`, the default: `compiled` on Linux, and `core` on macOS, in `bazel coverage` and with the build feature `low_memory_tests` (`--features=low_memory_tests`), which `consumer_low_ram.bazelrc` of rules_dart turns on from 1.8.
- `compiled`: the framework loaded and compiled (a core run of `gen_snapshot`, then an `app-jit --compile_all` run), so widget and golden tests do not JIT-compile the framework again.
- `core`, the default until 1.8: the framework loaded, not compiled. Each running `flutter_tester` holds less memory, the snapshot action is faster and its output smaller, and widget tests start slower. To go back to it:

```
# .bazelrc
build --@rules_flutter//flutter:test_snapshot_kind=core
```

macOS always takes `core`, from 1.9.1 on. In 1.9.0 it took `compiled`, and `flutter_tester` crashed at startup on some Macs (`exited with code -10 before connecting to the harness`, or `Snapshot is misaligned`); on 1.9.0, set `core` as above.

Set it on a `build` line: `test` inherits it, so `build` and `test` share one analysis. `--config=fast_tests`, in `flutter/dev.bazelrc` and in the `.bazelrc` that [`init`](#new-project) 1.8 wrote, sets `compiled` and is needed no more.

`compiled` makes `bazel coverage` faster too (15 test files again: 46 s to 36 s), with more memory for each running test (240 MB to 460 MB). The coverage of your own libraries is the same. Coverage of the framework itself, which only a filter such as `--instrumentation_filter=.` asks for, then lists a few more lines (0.2 %), so `auto` does not take it there.

The snapshot is the same on every CPU of one architecture, so a remote cache or remote execution can share it.

Tested with Flutter 3.47.9 and 3.50.3 (Linux and macOS) and 3.44.8 (Linux). On Linux, `--debug` breakpoints in the test file and in framework files hit, and `bazel coverage` with branch coverage writes the same LCOV for your own libraries as with `core`.

Measured on a GitHub-hosted Linux runner (4 CPUs, 16 GB, Flutter 3.47.9) with small test files, one test at a time:

| | `core` | `compiled` |
| --- | --- | --- |
| Widget test, wall | 2.31 s | 1.32 s |
| Golden test, wall | 1.31 s | 0.49 s |
| Plain `test()` file, wall | 0.29 s | 0.21 s |
| Snapshot action, time | 0.3 s | 8.7 s |
| Snapshot action, peak memory | 190 MB | 910 MB |
| Snapshot on disk | 72 MB | 252 MB |

Whole commands, `core` against `compiled`, on three or more hosted machines for each system (Linux: 4 CPUs, 16 GB; macOS, where only 1.9.0 has `compiled`: 3 CPUs, 7 GB; medians, Flutter 3.47.9):

| | Linux | macOS |
| --- | --- | --- |
| First build and run, 1 test file | 5 to 8 s longer | 8 to 10 s longer |
| First build and run, 15 test files | 1 to 2 s longer | 3 to 10 s longer |
| First build and run, 30 test files | 1 to 6 s shorter | no clear difference |
| First build and run, 100 test files | about 30 s shorter | about 30 s shorter |
| One test after an edit | 2.06 s to 1.40 s | 0.55 s shorter (slow, uneven machines) |
| 100 test files after an edit of a library they share | 95 s to 61 s | 116 s to 78 s |
| The same with `flutter test` (with one test per CPU, `--concurrency`) | 117 s (97 s) | 227 s (131 s) |
| Memory for each running test, one alone | 195 MB to 369 MB | 144 MB to 247 MB |
| Memory for each running test, whole suite | 166 MB to 283 MB | 144 MB to 243 MB |

In an earlier measurement on one Linux machine the first build was already shorter with 40 files: 23.9 s against 20.1 s with the snapshot action included.

Use `core`:

- when you run the whole suite and the machine is short of memory (`consumer_low_ram.bazelrc` does it for you): Bazel runs about one test per CPU, and each needs 100 to 120 MB less (`--local_test_jobs=N` also runs fewer at once);
- when most test files are plain `test()`: each tester holds over 100 MB less, for 0.07 s more;
- on CI without a cache and with fewer than about 20 widget test files: the first build takes longer than the tests save.

`bazel build //...`, and a lint that builds everything, build the snapshot too: 252 MB, and a second one if some of your tests track widget creation and others do not. The setting has no effect with `--@rules_flutter//flutter:test_snapshot=false`, on macOS, or on Windows, where Flutter's test engine only starts from the snapshot built into it.

#### flutter_test_assets

In a project's own package (the directory of `pubspec.yaml`), `flutter_test` targets whose `pubspec` is `pubspec.yaml`, whose `pubspec_srcs` and `pub_packages` match the project's, and that set no `asset_transformers`, `build_name`, `build_number`, or code assets automatically share one hidden `flutter_test_assets` target for the package instead of running one bundle action per test. That shared tree's `NOTICES` holds the project's `pub_packages` (plus its own `NOTICES`/`LICENSE`), matching stock `flutter test`'s `unit_test_assets`, rather than each test's own `deps` closure.

Set `test_assets` on a `flutter_test` to point at a `flutter_test_assets` target explicitly, or `test_assets = False` to opt out and keep the test's own per-test bundle (for closure-scoped `NOTICES`, say). Tests with differing `pubspec_srcs`, `asset_transformers`, `build_name`, `build_number`, or code assets (`native_assets`) also keep their own per-test bundle.

For tests with no `pubspec` at all, each writes a debug `flutter_assets/` tree from a synthesized pubspec: by default from 1.18.0 (`--@rules_flutter//flutter:test_bundle_hub_packages=false`), a pubspec-less test without an explicit `pub_packages` drops the hub edge and lists only the packages its `deps` reach (plus `sky_engine` in the package config for `NOTICES`, not in `dependencies:`), so an unrelated package neither enters its bundle nor invalidates it (when `pubspec` is a `select(...)` resolving to `None`, the bundle omits the hub, though the macro-defaulted `pub_packages` edge remains in `cquery`, or `hub_packages_default` in target config when `pub_packages` is also a `select(...)` resolving to `None`). Unlike stock `flutter test` (which bundles every dependency and dev dependency of the project's `pubspec.yaml` and every package's licence from `package_config.json`), a lean pubspec-less test leaves out hub packages outside its `deps`. Set `pub_packages = "@<hub>//packages:main"` on the test, set `pubspec = "pubspec.yaml"` (with `pubspec_srcs` for any assets, fonts, or shaders it lists; it uses `@<hub>//packages:main` unless you also pass `pub_packages = "@<hub>//packages"` for dev-only licences in `NOTICES.Z`), or pass `--@rules_flutter//flutter:test_bundle_hub_packages=true`. `flutter_test_assets` bundles a tree once, from its own `deps` and `pub_packages`, and the label flag `//flutter:test_assets` hands it to those tests:

```
flutter_test_assets(name = "test_assets", deps = ["@deps//:flutter"])
```

```
# .bazelrc
test --@rules_flutter//flutter:test_assets=//app:test_assets
```

The flag is opt-in; unset, each pubspec-less test bundles its own tree, but none compiles the framework's two shaders: they are compiled once for `flutter_tester` and copied into each tree. With the flag set, a test without its own `test_assets` (and not `test_assets = False`) shares the flag's tree unless it has something of its own to bundle: a `pubspec`, `pubspec_srcs`, `asset_transformers`, `build_name`, `build_number`, or code assets. Such a test bundles its own, as before. A test on a shared tree sees the shared `flutter_test_assets` target's `NOTICES`, not one built from its own closure; set `test_assets = False` (or leave the flag unset for pubspec-less tests) if it needs its own.

#### flutter_prebuilt_test

Runs an already built test kernel under the same `flutter_tester` runtime — the same runner, protocol, env contract, JUnit XML and golden handling as `flutter_test` — without compiling anything itself. Use it when your own pipeline builds the kernel: split a large suite so one kernel build feeds many test shards, or reuse one kernel across targets whose test env differs. A `flutter_test` exposes exactly what it needs as output groups:

```starlark
filegroup(
    name = "widget_test_kernel",
    srcs = [":widget_test"],
    output_group = "test_kernel",
)

filegroup(
    name = "widget_test_assets",
    srcs = [":widget_test"],
    output_group = "test_assets",
)

flutter_prebuilt_test(
    name = "widget_prebuilt_test",
    dill = ":widget_test_kernel",
    assets = ":widget_test_assets",
)
```

`test_kernel` is the test `.dill`, `test_base_kernel` the base dill it links against at run time (empty for whole-program kernels), `test_assets` its `flutter_assets/` tree, and `test_library_tags` the entrypoint's `@Tags` as a `{"tags": [...]}` JSON file, for `flutter_prebuilt_test`'s `library_tags`. The assets tree comes from a `flutter_test`'s `test_assets` group, bundled for the `tester` platform from the test's `pubspec` as `flutter test` bundles it; rules_flutter has no separate rule that builds one.

To compile the kernel yourself, write the bootstrap with `flutter_test_bootstrap` from `@rules_flutter//flutter:utils.bzl` (merging `FLUTTER_TEST_BOOTSTRAP_ATTRS` into your rule's attrs for the golden block) and compile it as the entry point with `flutter_kernel_compile_action` (passing the bootstrap as `main`); then run the resulting dill under `flutter_prebuilt_test`. Extract the suite's `@Tags` with the public `//flutter/private/tools:extract_library_tags` tool and feed the JSON to `library_tags`, or the suite runs without its root-group tags. A kernel compiled from any other entry point does not dial the harness back and fails to connect. `e2e/hello_world/custom_test_kernel.bzl` is this pipeline as a running target, over the same suites its `flutter_test` twins run. For the modular variant — one entry-module compile against the dependency outlines plus a link, so body-only edits never recompile the whole program — use `flutter_modular_test_kernel` instead; `e2e/hello_world/custom_modular_test_kernel.bzl` is that pipeline as a running target, in both link modes. By default the link is complete (`use_base_dill = False`): every reachable module lands in the kernel and it runs under `flutter_prebuilt_test` with no `base_dill` — `:widget_modular_prebuilt_test` is that green run. With `use_base_dill = True` the kernel delta-links against the shared `flutter_test` base dill instead and the returned base dill must reach `flutter_prebuilt_test`'s `base_dill`: the delta is incomplete without it and `flutter_tester` aborts before connecting when it is missing — `:widget_modular_based_prebuilt_test` is that green run, fed from the kernel's `test_base_kernel` group.

### flutter_integration_test

Builds a Flutter application with an integration test (`package:integration_test` / `package:flutter_test` `WidgetTester` code) compiled in as its entrypoint, runs it on the target platform, and collects results as a Bazel test.

```starlark
load("@rules_flutter//flutter:defs.bzl", "flutter_integration_test")

flutter_integration_test(
    name = "app_test",
    platform = "web",
    package_name = "my_app",
    main = "integration_test/app_test.dart",
    app_srcs = glob(["lib/**/*.dart"]),
    pubspec = "pubspec.yaml",
    pubspec_srcs = glob(["assets/**"]),
    deps = [
        "@deps//:flutter",
        "@deps//:flutter_test",
        "@deps//:integration_test",
    ],
)
```

When `main` is omitted and `srcs` lists multiple `*_test.dart` files (for example `srcs = glob(["integration_test/*_test.dart"])`), `flutter_integration_test` compiles them together into one program — importing each file in deterministic sorted path order and wrapping its `main()` in a `group` named after the file — instead of compiling the app, linking native runners, and booting an emulator or simulator once per file. All files in that program share one app process, global variables, plugin state, and window, so any test that depends on a fresh process should stay in its own target. Pass Bazel's `shard_count` attribute to split the suite's test cases across parallel runner shards without recompiling the app (any shard that draws zero cases when `shard_count` exceeds the test count still passes).

For `platform = "web"`, add `flutter_web_sdk` and `flutter_chrome_headless_shell` to `use_repo(flutter, ...)` in `MODULE.bazel`, and add `integration_test: {sdk: flutter}` under `dev_dependencies` in `pubspec.yaml`. The test runner serves the compiled web bundle from `127.0.0.1` on an ephemeral port, launches the hermetic pinned `chrome-headless-shell` binary of the target platform (the `linux64` or `linux-arm64` build with its pinned shared-library closure on Linux, the `mac-arm64` or `mac-x64` build on macOS; `--no-sandbox`, `--disable-dev-shm-usage`), drives the in-app `WidgetTester` suite over a WebSocket channel, and fails the test on any assertion failure, uncaught error, browser crash, or timeout. The test is compatible only with Linux and macOS target platforms (merged with your `target_compatible_with`), so `bazel test //...` elsewhere skips it without downloading the browser, and naming it there fails on the constraint `web_integration_test_requires_linux_or_macos`.

For `platform = "linux"`, the rule compiles the Linux desktop GTK runner, Dart kernel (or AOT `libapp.so`), bundled `flutter_assets/`, and any transitive native Linux plugins (`flutter_linux_plugin_library`) into a Linux application bundle. At test time, the runner starts a hermetic `Xvfb` virtual display (`@flutter_linux_headless_runtime`, choosing a free display via `-displayfd`) and runs the app against sha256-pinned GTK3, GLib, fontconfig, and Mesa `llvmpipe` software-rasterizer shared libraries — requiring no host X server, `Xvfb`, or GTK installation. The test carries `target_compatible_with = ["@platforms//os:linux"]` (merged with yours), so `bazel test //...` skips it on macOS and Windows.

For `platform = "android"`, the test app's Android side is the app's own Android project, built from its pinned Gradle model (see [docs/android-model.md](docs/android-model.md)): load `flutter_android_app` from the pin's `defs.bzl` and pass the function as `android_app = flutter_android_app` (`android_variant` names a variant other than `debug`, such as `devDebug` for a flavor or `profile` / `devProfile` for profile mode; `profile = True` automatically maps `debug` -> `profile` and `<flavor>Debug` -> `<flavor>Profile`). Add `flutter_android_headless_runtime` to `use_repo(flutter, ...)` in `MODULE.bazel`. The rule compiles the app with the integration test as its entrypoint and hands that Dart program to the app macro, so the APK has the app's manifest, resources, application id and the plugins of its `pubspec.yaml`, as with `flutter test integration_test`. At test time on Linux (`x86_64` with `/dev/kvm`), the runner boots a hermetic sha256-pinned Android 35 `aosp_atd` `x86_64` emulator headless (`-no-window`, `-gpu swiftshader_indirect`, `-accel on`) against its pinned shared-library closure (`@flutter_android_headless_runtime`), installs the APK and starts its launcher activity via `adb`, forwards the test harness WebSocket port over `adb reverse`, and fails the test on any assertion failure, uncaught error, native crash, ANR, or timeout. Passing `--@rules_flutter//flutter:android_emulator_snapshot` saves a host-local AVD snapshot once per build and boots Android integration and drive tests from a private copy (falling back to cold boot if snapshot loading fails); see [docs/TESTING.md](docs/TESTING.md).

### integration_test on the iOS simulator

With `platform = "ios"`, `flutter_integration_test` builds the app for the iOS simulator and drives its in-app `WidgetTester` suite there. The package needs the conventional `ios/Runner/` sources (as generated by `flutter create --platforms=ios .`): the macro bundles the integration test as the `flutter_application` entrypoint, wraps it in a `flutter_ios_app`, rebuilds that app for the simulator in debug through `flutter_ios_simulator_debug_app` (`-c dbg` plus `--ios_multi_cpus=sim_arm64` on the app only — the simulator runs the JIT engine, never AOT), and runs it through the iOS test rule. At test time on a macOS host with Xcode and a simulator runtime, the runner boots a simulator, installs the `.ipa` via `simctl`, resolves the app's data container with `simctl get_app_container` and writes the per-launch harness WebSocket URL into a file under its `tmp/` (there is no fixed port; on iOS `Platform.environment` is always empty, so a launch-environment variable cannot carry the URL — the in-app bootstrap reads the file), launches the app by bundle id, and fails the test on any assertion failure, uncaught error, crash, or timeout — including a run that executes zero cases.

```starlark
flutter_integration_test(
    name = "app_test",
    platform = "ios",
    package_name = "my_app",
    main = "integration_test/app_test.dart",
    app_srcs = glob(["lib/**/*.dart"]),
    pubspec = "pubspec.yaml",
    pubspec_srcs = glob(["assets/**"]),
    deps = [
        "@deps//:flutter",
        "@deps//:flutter_test",
        "@deps//:integration_test",
    ],
)
```

The bundle id defaults to `com.example.<package path>.<name>.<label hash>` — the readable test name plus a short deterministic hash of the test target's full label — so two tests never share one (the simulator refuses a second install under a known id); pass `ios_bundle_id` to take control with a fixed id, used verbatim. The per-launch harness URL carries a random per-run token the harness checks, so a stray dial-back from another run is refused, never adopted. The generated test carries the `exclusive` tag (merged with your `tags`), so Bazel never runs two simulator tests at once. Pass `ios_runner_srcs` / `ios_info_plist` to override the conventional `ios/Runner/*.swift` discovery and `ios/Runner/Info.plist`. The app, debug-app, and test targets carry `target_compatible_with = ["@platforms//os:macos"]`, so `bazel test //...` skips them on Linux; the bootstrap and kernel-compile targets stay portable. See `e2e/integration_ios` for the full workspace: a counter + asset app with a Swift method-channel plugin, a green suite, and a `manual` red twin proving failures are loud. The red twin (`//:app_test_red`) carries one deliberately wrong expectation; its run fails with `RED_TWIN_MUST_FAIL` in the output, which the CI red-twin step asserts — if that string is missing, the harness swallowed a failure.

| Attribute | Description |
|---|---|
| `platform` | Target platform (`"web"`, `"linux"`, `"android"`, or `"ios"`). Defaults to `"web"`. |
| `main` | Integration test Dart entrypoint. Optional when `srcs` contains a single `.dart` file or one or more `*_test.dart` files. |
| `srcs` | Integration test Dart source files. When `main` is omitted, a single file (or single `*_test.dart` file) is used as the entrypoint; multiple `*_test.dart` files are bundled into one program, each wrapped in a `group` named after the file. |
| `app_srcs` | Application Dart source files compiled alongside the integration test. |
| `deps` | `dart_library`, `flutter_library`, or `flutter_plugin` targets (`@deps//:flutter`, `@deps//:flutter_test`, `@deps//:integration_test`, or application libraries and plugins). |
| `pubspec`, `pubspec_srcs`, `pub_packages` | The app's `pubspec.yaml`, the files it names, and the packages of the lock, as on `flutter_application`; `pubspec` is not defaulted here. See [Assets](docs/assets.md). |
| `flavor` | Application flavor (`"dev"`, `"prod"`, etc.). Sets `FLUTTER_APP_FLAVOR` and bundles the pubspec's assets for that flavor. Defaults to the pubspec's `flutter: default-flavor:` in a project of a `flutter.pub` lock (as `flutter test integration_test` builds it), else `""` (no flavor); `flavor = ""` written out builds without one. |
| `package_name` | Dart package name. Defaults to the pubspec's `name:` in a project of a `flutter.pub` lock (another value fails, unless `pubspec` names another package's file), else to the target's name. |
| `compiler` | Web compiler (`"dart2js"` or `"dart2wasm"`). Defaults to `"dart2js"`. |
| `renderer` | Web renderer (`"canvaskit"` or `"skwasm"`). Defaults to matching `compiler`. |
| `gtk_app_id` | Linux GTK application identifier (`platform = "linux"`). Defaults to `"com.example.flutter_integration_test"`. |
| `window_title` | Linux GTK window title (`platform = "linux"`). Defaults to the target name. |
| `profile` | Build the test app in profile mode (`False` by default). On `platform = "linux"`, the app, its engine and its packages are built with `-c opt --@rules_flutter//flutter:profile`, whatever the command line says. On `platform = "android"`, it maps `android_variant` to its profile build type (`"debug"` -> `"profile"`, `"<flavor>Debug"` -> `"<flavor>Profile"`, keeping `"profile"` / `"<flavor>Profile"` unchanged; fails on non-debug/profile variants such as `"release"`). The pin must include that profile variant. |
| `android_app` | Required for `platform = "android"`: `flutter_android_app` of the pin's `defs.bzl`, passed as the function. |
| `android_variant` | The app variant to build (`platform = "android"`). Defaults to `"debug"`; `"devDebug"` for a flavor; `"profile"` or `"devProfile"` for profile mode. With `profile = True`, debug variants map to their profile counterpart; setting `"profile"` or `"<flavor>Profile"` directly also builds the Dart payload in profile mode. |
| `ios_bundle_id` | iOS CFBundleIdentifier (`platform = "ios"`). Defaults to `"com.example.<package path>.<name>.<label hash>"` (label hash keeps distinct targets distinct), used verbatim when set. |
| `ios_runner_srcs` | Runner Swift sources (`platform = "ios"`). Defaults to `None`, which discovers the package's `ios/Runner/*.swift`. |
| `ios_info_plist` | `Info.plist` override (`platform = "ios"`). Defaults to `None`, which preprocesses the package's `ios/Runner/Info.plist`. |
| `include_tags` | Run only tests matching every one of these `package:test` tag selectors, as `flutter test --tags` intersects them. An attribute selection that matches no test fails the target. |
| `exclude_tags` | Skip tests matching any of these `package:test` tag selectors, as `flutter test --exclude-tags` unions them. Wins over `include_tags`. A `--test_env=FLUTTER_TEST_TAGS=...` (or `FLUTTER_TEST_EXCLUDE_TAGS`) value at run time overrides the attribute. A `@Tags` on the test entrypoint itself (or on each `*_test.dart` file in a multi-file suite, scoped to that file's group) is extracted at build time and always honoured; a `@Tags` on a helper file stays invisible, as under `flutter test`. |
| `shard_count` | Standard Bazel test attribute: splits the suite's test cases into contiguous shares across parallel shards without recompiling the app. |

### flutter_drive_test

Launches an app on a device, then runs a Dart driver script on the host against it, the way `flutter drive` and `package:flutter_driver` do. The device is the hermetic, pinned headless Android emulator for an Android app, or an iOS simulator for an iOS simulator app. `flutter_integration_test` runs the test inside the app; `flutter_drive_test` runs a script on the host against the running app. The test passes when the driver exits 0 and fails with the driver's exit status otherwise. The app is terminated and any emulator or simulator the test booted is shut down when the test ends, pass or fail, and a launch timeout names the step that timed out.

```starlark
load("@android_model//:defs.bzl", "flutter_android_app")
load("@rules_flutter//flutter:android.bzl", "flutter_drive_test")

# The debug app, built from the pinned Gradle model (docs/android-model.md).
flutter_android_app(
    name = "app_android",
    application = ":app",
)

# Host Dart and `flutter_driver` come from the toolchain and the pinned pub
# lock, never the host machine. `driver` may also point at a `dart_binary`.
flutter_drive_test(
    name = "drive_test",
    app = ":app_android_apk",
    driver = "test_driver/main_test.dart",
    deps = [
        "@deps//:flutter_driver",
        "@deps//:test",
    ],
)
```

For an iOS simulator app, load the rule from `@rules_flutter//flutter:ios.bzl` (it is exported from both files) and pass the simulator build of the app (`flutter_ios_simulator_debug_app`) as `app`; an iOS simulator `app` makes the test `enormous`, `exclusive` and macOS-only automatically:

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_drive_test", "flutter_ios_app", "flutter_ios_simulator_debug_app")

flutter_ios_app(name = "app_ios", application = ":app", bundle_id = "com.example.app")

flutter_ios_simulator_debug_app(name = "app_ios_sim", app = ":app_ios", tags = ["manual"])

flutter_drive_test(
    name = "drive_ios_test",
    app = ":app_ios_sim",
    driver = "test_driver/main_test.dart",
    deps = ["@deps//:flutter_driver", "@deps//:test"],
)
```

Build the app in debug mode (`bazel test :drive_test`; `flutter_ios_simulator_debug_app` transitions the iOS app to debug simulator automatically): a release app hosts no Dart VM service for the driver to connect to.

| Attribute | Description |
| --- | --- |
| `app` | Required. The app under test: the `<name>_apk` of a debug `flutter_android_app` of the pin's `defs.bzl`, or an iOS simulator app (an `.ipa`) as `flutter_ios_simulator_debug_app` builds it. An iOS simulator `app` tags the test `exclusive` and restricts it to macOS (`size = "enormous"`). A target of neither kind fails analysis naming `app`. |
| `driver` | Required. The host driver — either a `.dart` script (compiled with the hermetic Dart toolchain against `deps` and `srcs`) or a `dart_binary` target. Its exit status is the test's. A missing `driver` fails analysis naming `driver`. |
| `android_package` | A fallback for `bundle_id` on iOS. An Android app names its own application ID (the Gradle project's); set this only to override it. |
| `bundle_id` | Optional bundle identifier of an iOS simulator `app`; defaults to the app's `CFBundleIdentifier` (or `android_package`). |
| `deps`, `srcs` | Optional Dart dependencies (from the pinned pub lock) and helper `.dart` files when `driver` is a `.dart` script. |
| `data`, `env` | Optional runtime files and extra environment variables (`$(rlocationpath ...)` expanded over `data`). |
| `size`, `tags` | `size` defaults to `large` (`enormous` for an iOS simulator `app`); `manual` is always added to `tags` (`exclusive` too on iOS), so the test stays out of wildcard test runs. |

Supported device kinds are the Android emulator and the iOS simulator. The driver runs with these variables in its environment, on top of the test's own:

| Variable | Android emulator | iOS simulator |
| --- | --- | --- |
| `VM_SERVICE_URL` | The app's Dart VM service URI, forwarded to the host (`http://127.0.0.1:<port>/<token>=/`), as `package:flutter_driver` reads it. | The app's Dart VM service URI (`http://127.0.0.1:<port>/<token>=/`); the simulator shares the host's loopback. |
| `FLUTTER_DRIVE_VM_SERVICE_URI` | The same URI. | The same URI. |
| `FLUTTER_DRIVE_ANDROID_SERIAL` | The emulator's `adb` serial. | Not set. |
| `FLUTTER_DRIVE_IOS_UDID` | Not set. | The simulator's UDID. |
| `FLUTTER_DRIVE_PACKAGE` | The `android_package` (or app's application ID). | The bundle id. |

The Android leg uses the same pinned emulator and `adb` as `flutter_integration_test(platform = "android")` (x86_64 API 35, KVM required), so it adds no download. The iOS leg boots or reuses a simulator through `xcrun simctl` the way `flutter_integration_test(platform = "ios")` does and needs only the runner's Xcode and a simulator runtime; it adds no download either, and a simulator that was already booted is left running.

### flutter_plugin

Declares a Flutter plugin written in your workspace: its Dart code plus per-platform native implementations. Plugins from pub do not need this; the hub declares them.

```starlark
flutter_plugin(
    name = "multiply_plugin",
    srcs = ["lib/multiply_plugin.dart"],
    dart_plugin_class = "MultiplyPlugin",
    native_deps = ["//:multiply"],
    platforms = ["macos", "linux", "windows", "ios"],
)
```

| Attribute | Description |
|---|---|
| `srcs` | Dart sources. |
| `deps` | `dart_library` or `flutter_library` targets. |
| `platforms` | The platforms the plugin supports. |
| `dart_plugin_class` | The Dart class registered with the engine at startup. |
| `plugin_class` | The native plugin class, for plugins with a native registration. |
| `android_package` | The Java package of the Android `plugin_class`. Required when `platforms` lists `android` with a `plugin_class`. |
| (Android) | A plugin's Kotlin or Java is its own Android project (`android/build.gradle`), built as part of the Gradle model of the app that depends on the package. |
| `linux_libs` | `flutter_linux_plugin_library` targets auto-wired into `flutter_linux_app` and `flutter_integration_test(platform = "linux")`. |
| `native_deps` | Shared libraries bundled for `dart:ffi`. |
| `code_assets` | `dart_code_asset` targets the package's Dart binds with `@Native`, usually inside a `select()` on platform. A package's own `hook/build.dart` needs none. |
| `data` | The package's `pubspec.yaml`, its licence, and the files its pubspec names (assets, fonts, shaders), as on `flutter_library`. |
| `resources` | Non-Dart files the package ships inside `lib/`. |
| `package_name`, `language_version`, `version` | The package's name, language version, and version. |
| `link_hook` | The package's `hook/link.dart`. See [Link hooks](#link-hooks). `flutter_library` takes it too. |

A plugin's native code is its own target. Swift goes in a `flutter_apple_plugin_library` per platform, passed as `apple_libs`. Kotlin or Java stays in the plugin's stock Android project (`android/build.gradle`, its manifest with receivers, services and permissions): an app that names the package as a path dependency has that project in its Gradle build and so in its pin, and the pin's targets compile it, register its plugin class through the Flutter tool's registrant and merge its manifest. `e2e/plugin_example/glass_plugin` and `e2e/integration_android/android_greeting_plugin` show both.

A plugin may mix Objective-C and Swift in one `flutter_apple_plugin_library`. The Swift half compiles into the `<module_name>` module and publishes `<module_name>-Swift.h`; the Objective-C half compiles after it and reaches Swift with `#import "<module_name>-Swift.h"`. Only the declarations Swift marks `@objc` appear in that header. In the other direction, Swift reaches the plugin's Objective-C declarations through a `<module_name>-Bridging-Header.h` or by importing the headers-only `<module_name>_objc` Clang module. The public target still carries both halves' objects, headers, `SwiftInfo` and `FlutterApplePluginInfo`, so `apple_libs` on `flutter_plugin` and the runner link them unchanged. `bazel build` of the public target compiles all of the plugin's own native code, as an app's link does: its default outputs hold the archives of every target of its package that the plugin links. So a pure-ObjC plugin (whose `.m` sources compile in `_<name>__objc`) and a plugin whose `deps` name a target of its own package (a SwiftPM plugin's local C-family target) are the same merge over a `_<name>__swift` library; a pure-Swift plugin without such deps stays one `swift_library`. `e2e/plugin_example/mixed_plugin` is the build fixture.

`e2e/ffi_example` shows a plugin built on Native Assets, `e2e/ffi_plugin_example` one with a Dart plugin class and `native_deps`, and `e2e/plugin_example` one with a Dart plugin class only.

### Asset keys

Keys are the Flutter tool's own, since the tool writes the bundle. An app's assets and shaders are keyed by the path its pubspec gives, relative to the pubspec's directory: `assets/logo.png` named by `apps/sub/pubspec.yaml` loads as `assets/logo.png`, and `shaders/ripple.frag` is where `FragmentProgram.fromAsset` looks for it. A package's are keyed `packages/<package>/<path>`. Every file in `pubspec_srcs` must sit under the pubspec's directory; one outside it fails analysis, naming the file and the directory. App, `flutter_test` (`test_assets`) and `flutter_integration_test` bundles key alike.

### Link hooks

A package can decide what it ships from how the app uses it. Mark a `final class` with `@RecordUse()` from `package:meta` (1.19 or later), and write a `hook/link.dart` that reads the recorded uses with `package:record_use` and emits data assets with `package:data_assets`. The hook may import pure Dart from its own package's `lib/`, not Flutter.

```starlark
flutter_plugin(
    name = "symbols",
    srcs = glob(["lib/**/*.dart"]),
    link_hook = "hook/link.dart",
    platforms = [],
    deps = ["@deps//:data_assets", "@deps//:hooks", "@deps//:meta", "@deps//:record_use"],
)

flutter_application(
    name = "app",
    link_hook_assets = ["package:symbols/index.json"],
    deps = [":symbols", "@deps//:flutter"],
    # ...
)
```

Keep the hook file out of `srcs`. Bazel names every output before anything runs, so the application lists each data asset its packages' hooks emit. A hook that emits a data asset not listed, skips one that is, or reports an error fails the build with its own message. In a release or profile build, every package in `deps` that has a `link_hook` runs even when `link_hook_assets` is empty. On Flutter lines before 3.50, the kernel embeds a pre-link manifest (including code assets routed `ToLinkHook(...)`) before link hooks run, so a linked code asset whose final id, link mode, or file name differs from or is absent from that pre-link manifest fails the build.

In a release or profile build the kernel compile records the uses (`--recorded-uses`), each hook runs over them, and the assets are bundled at `flutter_assets/packages/<package>/<name>`, listed in `AssetManifest`, and loaded with `rootBundle.load('packages/<package>/<name>')`. Debug builds are JIT compiles, which record nothing: no hook runs and no asset is bundled, so load what the hook would have indexed on demand there. `e2e/_overlay_tests/link_hooks` is a working example, including the failing case.

### Lower-level rules

These are what `flutter_application` is made of. Most apps never need them.

| Rule | What it does |
|---|---|
| `flutter_kernel_target` | Compiles Dart to a kernel `.dill` with Flutter's patched platform kernel. |
| `flutter_aot_target` | Compiles Dart to an AOT shared library (`.so` on Linux and Android, `.dylib` on macOS) with `gen_snapshot`. |
| `flutter_pub_packages` | Packages of a pub lock, for an app's `pub_packages`. A Flutter hub declares `@<hub>//packages:main`, those its regular dependencies reach, and `@<hub>//packages`, every one. |
| `flutter_native_library` | Declares a native library: a `native_deps` entry, or a `flutter_web_bundle`'s `native_modules` entry (a `.wasm` module). Its `binding_contract` is deprecated, ignored and removed in 2.0.0; a target that sets it prints one warning (#921). |
| `flutter_data_asset` | Declares a Dart data asset, from `@rules_flutter//flutter:native_assets.bzl`; it is bundled at `flutter_assets/packages/<package>/<name>`. Code assets are rules_dart's `dart_code_asset`, or a package's build hook. |

#### flutter_apple_plist_values

Substitutes `$(VAR)`, `${VAR}`, and `$(VAR:default=x)` placeholders in an Apple XML `Info.plist` or `.entitlements` file for standalone `rules_apple` targets (such as `ios_extension` or `macos_extension`).

```starlark
load("@rules_flutter//flutter:defs.bzl", "flutter_apple_plist_values")

flutter_apple_plist_values(
    name = "widget_plist",
    src = "ios/Widget/Info.plist",
    values = {"APP_DISPLAY_NAME": "My Widget"},
    value_files = {"MAPS_API_KEY": "config/maps_key.txt"},
)
```

| Attribute | Description |
|---|---|
| `src` | The XML `Info.plist` or `.entitlements` file to substitute. Required. |
| `values` | Map of placeholder variable names to XML-escaped replacement strings. Values cannot contain `$(...)` or `${...}` references. Accepts `select()`. |
| `value_files` | Map of placeholder variable names to single-file labels whose contents provide the replacement strings (trailing newlines stripped; read inside the build action without appearing on the command line). Values are still embedded in the built bundle and remote cache, so they are not true secrets. |

#### flutter_apple_xcframework_import

Imports one prebuilt Apple framework, either an `.xcframework` or a plain
`.framework`, for an iOS or macOS app. It is the supported path for a
vendored framework and for the frameworks a binary pod or SwiftPM binary
target brings. It declares the `rules_apple` import.

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_apple_xcframework_import")

flutter_apple_xcframework_import(
    name = "tinykit",
    framework = "TinyKit.xcframework",
    linkage = "static",
)
```

The signature is `flutter_apple_xcframework_import(name, framework, linkage =
"static", alwayslink = False, sdk_frameworks = [], weak_sdk_frameworks = [],
sdk_dylibs = [])`.

`framework` names the files of the single `.xcframework` or `.framework`
directory, usually a `filegroup`. The label's spelling decides the shape, so
the macro never resolves its files at load time. `linkage` is `"static"`
(default) or `"dynamic"`; it picks `apple_static_xcframework_import` or
`apple_dynamic_xcframework_import` for an xcframework, and
`apple_static_framework_import` or `apple_dynamic_framework_import` for a
plain framework. `alwayslink`, `sdk_frameworks`, `weak_sdk_frameworks` and
`sdk_dylibs` are forwarded to a static `rules_apple` import. Use
`alwayslink = True` for a framework whose Objective-C categories must load
(`-ObjC`).

A label that names neither shape, a `linkage` other than the two values, or
an argument a dynamic import cannot carry fails analysis with a message naming
the argument: the dynamic `rules_apple` imports take neither `alwayslink` nor
an SDK framework or dylib list.

#### Composing your own compile rules (`flutter:utils.bzl`)

A rule in another module can run the same kernel compile `flutter_application` uses, loading only `@rules_flutter//flutter:utils.bzl`:

```starlark
load(
    "@rules_flutter//flutter:utils.bzl",
    "FLUTTER_KERNEL_COMPILE_ATTRS",
    "FLUTTER_KERNEL_COMPILE_TOOLCHAINS",
    "compile_package_config",
    "flutter_kernel_compile_action",
    "flutter_kernel_compile_tools",
)
```

`flutter_kernel_compile_tools(ctx)` resolves the tool files (`dartaotruntime`, `kernel_filter_tool`, `frontend_server`, `platform_dill` — the release dill with `product = True`), `compile_package_config` writes the `package_config.json` (with `extra_roots` for packages that contribute no sources, such as `flutter` or `sky_engine` from the toolchain — the caller must also make those roots' files action inputs), and `flutter_kernel_compile_action(ctx, tools, sources, outputs, options, dills)` runs the compile: `flutter_kernel_sources(...)` names what it reads (`main`, `srcs`, `package_config`, plus `entrypoint_uri`, `filesystem_roots`, `native_assets_manifest` and `dart_plugin_registrant_uri`), `flutter_kernel_outputs(...)` what it writes (`output`, `recorded_uses`), `flutter_kernel_options(...)` how it runs (`aot`, `defines`, `extra_flags`, `target`, and `vm_flags` — allow-listed Dart VM flags before the snapshot: heap/GC sizing such as `--old-gen-heap-size=4096`, in megabytes, and bare diagnostics such as `--enable-asserts`), `flutter_kernel_dills(...)` the pre-compiled dills it builds on (`from_dill`, and `import_dill` — a pre-compiled summary passed as `--import-dill`), and a trailing `resource_set` constrains host resources. Merge `FLUTTER_KERNEL_COMPILE_ATTRS` into the rule's `attrs` and declare `FLUTTER_KERNEL_COMPILE_TOOLCHAINS`; the rule keeps its own `main`, `srcs` and `deps`.

Soundness rule for `vm_flags` and `extra_flags`: only the documented tuning flags may precede the snapshot — anything naming a file or a host side effect (`--packages`, `--*-dill`, `--platform`, `--native-assets`, `--timeline-recorder`, `--snapshot*`, `--observe`, `--dfe` and similar in `vm_flags`; any `frontend_server` flag naming a file the compile does not declare in `extra_flags`) fails the build at analysis. The guard behind the compile (`kernel_filter`) takes every allowed read from a manifest the action writes from its declared files — never from the compile argv — so a smuggled flag cannot widen what the compile may read.

Soundness rule for `import_dill`: `frontend_server` re-reads an imported dill's whole source closure on every compile, so the consuming compile must still declare those sources — the guard accepts the declared reads and refuses anything undeclared. Pass `--incremental` (via `extra_flags`) so the compiler does not additionally re-read the dill's own entry main. `e2e/smoke` shows the full chain from another module: a plain kernel, one with `vm_flags` and `resource_set`, and one consuming a real `import_dill` dill.

The same file also publishes the modular path the built-in `flutter_test` and app rules compile with when eligible: `flutter_kernel_module_aspect` (the same aspect object the built-in rules use, so a library's module action keeps its action key across built-in and custom pipelines), the `FlutterKernelModuleInfo` provider it produces, the `FLUTTER_MODULAR_KERNEL_ATTRS` / `FLUTTER_MODULAR_KERNEL_TOOLCHAINS` dicts a calling rule merges and declares, and two entry functions — `flutter_modular_test_kernel(ctx, test_uri, deps, output, use_base_dill = False)`, which writes the `flutter_test` bootstrap protocol entry, compiles it against the dependency outlines and links it (run the result under `flutter_prebuilt_test`), and `flutter_modular_app_kernel(ctx, main, package_name, srcs, deps, output, use_base_dill = False)`, which does the same for an app entry point with the debug platform dill prepended.

Use the whole-program path when the pipeline needs native assets: they route a custom modular kernel to a build error (it has no whole-program fallback). A custom kernel's `defines` and the global `extra_dart_defines` work as they do for the built-in rules: its `deps` edge makes them the closure's configuration, so every module and the entry compile with them; a value may hold a comma. Use the modular path when incremental rebuilds matter: a body-only edit to one library then recompiles only that library's module plus the entry/link actions, never the whole program — in both link modes. The default complete link (`use_base_dill = False`, as in rules_dart's `modular_executable_kernel`) puts every reachable module in the kernel, which runs with no `base_dill`; pass `use_base_dill = True` to delta-link against the shared `flutter_test` base instead, and feed the returned base dill to `flutter_prebuilt_test`'s `base_dill` exactly as a `flutter_test` kernel's `test_base_kernel` must. The delta pays off when many tests share one SDK base: each per-test dill stays small while the base builds once. A custom kernel with no `defines` leaves the configuration untouched, so its modules share their action keys with the built-in rules. `e2e/hello_world/custom_modular_test_kernel.bzl` is both pipelines as running targets: a custom modular test kernel over two `flutter_library` packages under `flutter_prebuilt_test` (complete and base-linked), and a custom modular app kernel.

Stability note: `flutter:utils.bzl` is stable for external use; its public symbols are `FLUTTER_KERNEL_COMPILE_ATTRS`, `FLUTTER_KERNEL_COMPILE_TOOLCHAINS`, `FLUTTER_MODULAR_KERNEL_ATTRS`, `FLUTTER_MODULAR_KERNEL_TOOLCHAINS`, `FLUTTER_TEST_BOOTSTRAP_ATTRS`, `FlutterKernelModuleInfo`, `compile_package_config`, `flutter_kernel_compile_action`, `flutter_kernel_compile_tools`, `flutter_kernel_dills`, `flutter_kernel_module_aspect`, `flutter_kernel_options`, `flutter_kernel_outputs`, `flutter_kernel_sources`, `flutter_modular_app_kernel`, `flutter_modular_test_kernel` and `flutter_test_bootstrap`. `flutter_kernel_compile_action` takes grouped parameter objects — `flutter_kernel_sources(...)`, `flutter_kernel_outputs(...)`, `flutter_kernel_options(...)` and `flutter_kernel_dills(...)` — so the flat keyword call shape is gone, but existing calls keep their command line and action keys.

### Code generation

Pub builders (json_serializable, freezed, go_router_builder, ...) run through rules_dart's `dart_build_runner`, which runs the package's own `build_runner` as one Bazel action and declares the files it writes. A package that imports Flutter also needs an SDK summary that includes the engine libraries (`dart:ui`, ...), built once by `build_runner_sdk_summary` from `sky_engine`:

```starlark
load("@rules_dart//dart:defs.bzl", "build_runner_sdk_summary", "dart_build_runner")
load("@rules_flutter//flutter:defs.bzl", "flutter_library")

# `@build_deps` is a rules_dart `pub.from_lock` hub over the same pubspec.lock
# (which must have build_runner 2.15.1 or newer).
build_runner_sdk_summary(
    name = "flutter_sdk_summary",
    embedder = "@flutter_sky_engine//:sky_engine",
    runner = "@build_deps//build_runner:runner",
)

dart_build_runner(
    name = "gen",
    outs = ["lib/routes.g.dart"],
    runner = "@build_deps//build_runner",
    sdk_summary = ":flutter_sdk_summary",
    deps = ["@deps//:flutter", "@deps//:go_router"],
)

flutter_library(
    name = "my_pkg",
    package_name = "my_pkg",
    srcs = ["lib/routes.dart", ":lib/routes.g.dart"],
    deps = ["@deps//:flutter", "@deps//:go_router"],
)
```

`e2e/build_runner` is the worked example (its root `BUILD.bazel` and `go_router_pkg/BUILD.bazel`). A hand-written generator is a `dart_binary` run by skylib's `run_binary`; `e2e/codegen` shows that shape, including generated code in dependency packages and hot reload over regenerated sources.

#### Localizations

A project with an `l10n.yaml` gets its localizations as `flutter build` and `flutter pub get` write them, with nothing in a BUILD file: no l10n target, no list of `.arb` files, no restated options.

```yaml
# l10n.yaml, beside pubspec.yaml (which sets `flutter: generate: true`)
arb-dir: lib/l10n
template-arb-file: app_en.arb
output-localization-file: app_localizations.dart
```

```starlark
flutter_application(
    name = "app",
    package_name = "my_app",
    main = "lib/main.dart",
    deps = ["@deps//:flutter", "@deps//:flutter_localizations"],
)
```

`l10n.yaml` decides what is written, with the Flutter tool's defaults for any key it leaves out, and the tool's own gen-l10n writes it (in the asset tool, from the release's `flutter_tools`), so `header`, `nullable-getter`, `untranslated-messages-file`, `use-deferred-loading`, `format` and every other option apply as they do for stock. The files land at the paths stock writes them to (`output-dir`, by default `arb-dir`), under `bazel-bin`. In that package, `flutter_library` and `flutter_application` targets whose `srcs` or `main` is under `lib/`, `flutter_web_app`, and every `flutter_test` and `flutter_integration_test` depend on a library of them; a copy the stock tool wrote into the source tree is left out of `srcs`.

A repository that commits the generated files and wants no generator in the build sets `gen_l10n = False` on the target (`flutter_library`, `flutter_application`, `flutter_test`, `flutter_web_app`, `flutter_integration_test`): it then compiles the committed files, gets no `_gen_l10n` or `_l10n` target and keeps `srcs` and `deps` as written. The default is `True`; in a package without `l10n.yaml` the attribute does nothing.

Bazel needs the names of the generated files before analysis. The `flutter` extension finds every project with an `l10n.yaml` among the directories of the `flutter.pub` locks, the members of their pub workspaces and their `path:` packages, and reads `l10n.yaml`, the `.arb` files of `arb-dir` and their `@@locale` through the pinned `yaml2json`. An `.arb` file without `@@locale` gets its language from its name, as the tool takes it (`app_en`, `app_pt_BR`, `app_zh_Hant`); when the tool reads a name differently, the action fails naming the file, and adding `@@locale` to it settles it. Adding or removing an `.arb` file, or editing `l10n.yaml`, is seen by the next build; editing an `.arb` file's messages reruns only the gen-l10n action.

A few things to know:

- **`l10n.yaml`, not `generate: true` alone.** As for stock builds, a project with `generate: true` and no `l10n.yaml` gets nothing generated; `flutter gen-l10n` run by hand is the only thing that uses the command-line defaults then.
- **A project of a lock.** Only the directory of a `flutter.pub` lock, the members of its workspace and its `path:` packages are read. A package with an `l10n.yaml` elsewhere gets nothing generated, and its imports of the generated files fail to compile. A `path:` package's `l10n.yaml` is read only when its pubspec sets `generate: true`; the tool does not generate for a dependency otherwise.
- **Which targets.** In that package, a `flutter_library`, `flutter_application` or `flutter_web_app` gets the generated library when its `srcs` or `main` is under `lib/`, or when its `srcs` is a `select()` (or `glob(...) + select(...)`), which a macro cannot read. A copy the stock tool wrote into the source tree is dropped only from a plain list `srcs`; with a `select()`, exclude it in your `glob`. The generated library imports `flutter`, `flutter_localizations` and `intl` from the hub the target's `deps` come from; when several hubs read the lock (iOS plugin-mode twins), each hub a target of the package uses gets its own library, and a target whose `deps` name no hub takes the first hub declared.
- **Macros.** `flutter_library` and `flutter_test` are legacy macros over the rules of the same name, so `bazel query` reports the kinds `flutter_library` and `flutter_test`. Their attributes are the rules' (tables below). Calling them from your own legacy macro works. In a package with localizations, calling them from a symbolic macro fails with Bazel's "existing_rule() can only be used while evaluating a BUILD file, a legacy macro, or a rule finalizer", and so does calling `flutter_test` from one in a project's package, which globs the project's `test/` ("glob() can only be used while evaluating a BUILD file or a legacy macro"). Declare those targets in the BUILD file or from a legacy macro. In any other package a `flutter_test` in a symbolic macro has to name its `dart_test_yaml_file` (`None` for none), as it is looked for with a `glob()` otherwise.
- **One package.** `arb-dir` and `output-dir` must be inside the project's own Bazel package (no `BUILD` file in between), as gen-l10n reads and writes there.
- **Formatting.** With `format: true` (the default) the files are formatted with the `formatter:` options of the project's own `analysis_options.yaml`, as stock does; `formatter:` options that only an `include:`d file sets are not applied.

`e2e/codegen` (`:l10n_test`) is the worked example; `e2e/integration_android` and `e2e/integration_ios` set `output-class` and `nullable-getter` in their `l10n.yaml`.

### Providers

**`FlutterSdkInfo`** comes from the toolchain and carries the engine binaries and SDK files a custom rule needs. Core host fields live directly on `@rules_flutter//flutter:toolchain_type`; lazy-fetched fields (`gen_snapshot`, `platform_kernel_dill_product`, `font_subset`, `engine_library`, `linux_sysroot`, `material_icons_font`) live on optional sub-toolchains so builds only download the repositories they use. Use `resolve_flutter_sdk_info(ctx)` with `FLUTTER_OPTIONAL_TOOLCHAINS` (from `@rules_flutter//flutter:providers.bzl` or `@rules_flutter//flutter:toolchain.bzl`) to merge them:

```starlark
load("@rules_flutter//flutter:providers.bzl", "FLUTTER_OPTIONAL_TOOLCHAINS", "resolve_flutter_sdk_info")

# In rule(..., toolchains = ["@rules_flutter//flutter:toolchain_type"] + FLUTTER_OPTIONAL_TOOLCHAINS):
sdk = resolve_flutter_sdk_info(ctx)
```

| Field | Type | Description |
|---|---|---|
| `version` | `str` | The Flutter SDK version, for example `"3.47.9"`. |
| `engine_revision` | `str` | The engine commit hash. |
| `version_defines` | `list[str]` | The `KEY=VALUE` defines `flutter build` adds to every compile from its SDK (`FLUTTER_VERSION`, `FLUTTER_CHANNEL`, `FLUTTER_GIT_URL`, `FLUTTER_FRAMEWORK_REVISION`, `FLUTTER_ENGINE_REVISION`, `FLUTTER_DART_VERSION`), which `FlutterVersion` reads; one the toolchain does not know is left out. |
| `dart` | `File` | Deprecated. The `dart` executable from the bundled Dart SDK; prefer `@rules_dart//dart:exec_tools_toolchain_type`. |
| `dartaotruntime` | `File` | The runtime for AOT snapshots. |
| `gen_snapshot` | `File` or `None` | The AOT compiler (resolved via `@rules_flutter//flutter:aot_toolchain_type`). |
| `host_gen_snapshot` | `File` or `None` | Host `gen_snapshot` binary matching `flutter_tester`, used for `flutter_test` base snapshots. |
| `frontend_server` | `File` | `frontend_server_aot.dart.snapshot`, for kernel compilation. |
| `platform_kernel_dill` | `File` | `platform_strong.dill`, the debug platform kernel. |
| `platform_kernel_dill_product` | `File` or `None` | `platform_strong_product.dill`, the release platform kernel (resolved via `@rules_flutter//flutter:product_tools_toolchain_type`). |
| `patched_sdk` | `Target` | The Flutter-patched Dart SDK root. |
| `icu_data` | `File` | `icudtl.dat`. |
| `tool_files` | `depset[File]` | Deprecated. All files in the bundled Dart SDK and patched SDK; prefer `@rules_dart//dart:exec_tools_toolchain_type` or the action-specific `dart_*_files` sets. |
| `dart_vm_files` | `depset[File]` | Minimal Dart SDK files needed to run the `dart` VM on a snapshot (`bin/dart`, `bin/dartvm`). |
| `dart_pub_files` | `depset[File]` | Minimal Dart SDK files needed for `dart pub` (`bin/dart`, `bin/dartaotruntime`, `bin/snapshots/dartdev_aot.dart.snapshot`, `version`). |
| `dart2wasm_files` | `depset[File]` | Minimal Dart SDK files needed for `dart compile wasm` (`bin/dart`, `bin/dartaotruntime`, `bin/snapshots/dart2wasm_product.snapshot`, `bin/wasm-opt`). |
| `dart2js_files` | `depset[File]` | Minimal Dart SDK files needed for `dart compile js` (`bin/dart`, `bin/dartvm`, `bin/snapshots/dart2js.dart.snapshot`). |
| `engine_library` | `Target` or `None` | The platform engine runtime library. `None` for mobile and web (resolved via `@rules_flutter//flutter:desktop_engine_toolchain_type`). |
| `linux_sysroot` | `Target` or `None` | The Chromium sysroot filegroup for Linux GTK3 builds (resolved via `@rules_flutter//flutter:desktop_engine_toolchain_type`). |
| `font_subset` | `File` or `None` | The `font-subset` binary (resolved via `@rules_flutter//flutter:product_tools_toolchain_type`). |
| `material_icons_font` | `File` or `None` | `MaterialIcons-Regular.otf` (resolved via `@rules_flutter//flutter:material_icons_toolchain_type`). |
| `assets_tool` | `FlutterAssetsToolInfo` or `None` | The asset tool of this release, compiled against its `package:flutter_tools`, which writes every asset bundle. See [Assets](docs/assets.md). |
| `impellerc` | `File` or `None` | The shader compiler. |
| `shader_lib` | `list[File]` | Shader include files for impellerc. |
| `target_os`, `target_arch` | `str` | The cross-compilation target, or empty for a native build. |

A Flutter workspace's Dart toolchain is the Dart SDK bundled with its Flutter release. Analysis, formatting, codegen, `dart_test` and `dart_binary` all use it, so the workspace downloads one Dart SDK, not two. A root module that registers its own Dart toolchain before `@flutter_toolchains` keeps it.

**`FlutterInfo`** is carried by `flutter_library` and `flutter_plugin`:

| Field | Type | Description |
|---|---|---|
| `plugins` | `list[struct]` | Plugin metadata, each with `name`, `platforms`, and `implements`. |
| `transitive_native_libs` | `depset[File]` | Shared libraries from plugins' `native_deps`. |

**`FlutterApplicationInfo`** is carried by `flutter_application` and consumed by the platform rules. A rule of your own can make one too: `aot_strip` is required, and every field added since has the default the table names.

| Field | Type | Description |
|---|---|---|
| `aot_output` | `File` or `None` | AOT native code. `None` in debug mode. |
| `aot_strip` | `bool` | Required. Whether `gen_snapshot` stripped `aot_output` (`--strip`); `False` without one. |
| `aot_object` | `File` or `None` | Unlinked Mach-O object (`--macho-object`) emitted beside an iOS `aot_output` under `--apple_generate_dsym` for `dsymutil`. Default `None`. |
| `obfuscation_map` | `File` or `None` | The obfuscation map, with `obfuscate` in a profile or release build. |
| `kernel_dill` | `File` or `None` | The kernel `.dill`. `None` in release mode. |
| `flutter_assets` | `File` | The `flutter_assets/` tree. |
| `icu_data` | `File` | `icudtl.dat`. |
| `native_libs` | `list[File]` | Shared libraries from `native_deps`. |
| `mode` | `str` | `"debug"`, `"profile"` or `"release"`. Default: from `is_debug`. |
| `is_debug` | `bool` | Deprecated: read `mode`. `True` for a debug build. |
| `flavor` | `str` | The flavor (`flavor`, else `default_flavor`), `""` for none. Default `""`. |
| `package_name` | `str` | The app's Dart package name. Default `""`. |
| `version_file` | `File` or `None` | The resolved version (flag, else attribute, else pubspec), as JSON `{"build_name": "1.2.3", "build_number": "4"}`; see [App version](#app-version). Default `None`. |
| `build_name_override`, `build_number_override` | `str` | What the build was told explicitly: the flag's value, else the attribute's; `""` when neither is set. Not the version: read `version_file`. Default `""`. |
| `target_os`, `target_cpu` | `str` | The target as Dart's build hooks name it: `android`, `ios`, `linux`, `macos`, `windows`; `arm`, `arm64`, `ia32`, `riscv64`, `x64`. Default `""`. |
| `debug_info` | `depset[File]` | The split debug info (`split_debug_info`). Default empty. |
| `package_config` | `File` | The `package_config.json` of the compile. |
| `native_assets_manifest` | `File` or `None` | The native-assets manifest, bundled as `NativeAssetsManifest.json`. |
| `bundled_code_assets` | `struct` | `struct(directory, libraries)` on every platform: a directory of build-hook libraries (Android, Linux, Windows, macOS, iOS), and on iOS also libraries by name (`dart_code_asset`). Default `struct(directory = None, libraries = [])`. |
| `bundled_data_assets` | `depset[FlutterDataAssetInfo]` | Native Assets `DataAsset`s, bundled under `flutter_assets/packages/<package>/<name>`. |
| `apple_privacy_manifests` | `depset[File]` | The plugins' `PrivacyInfo.xcprivacy` files. |
| `apple_privacy_bundles` | `depset[struct]` | Bundle metadata (`package`, `bundle_name`, `file`) for plugin privacy manifests. |
| `plugins` | `list[struct]` | The plugins of the closure, with `name` and `platforms`. |
| `minimum_os_version` | `str` or `None` | Explicit minimum Apple OS deployment target passed to `flutter_application`, or `None` when unset. Default `None`. |
| `apple_plugin_libraries`, `linux_plugin_libraries`, `windows_plugin_libraries` | `depset[struct]` | Unstable: only the rules' own macros read them. |

**`FlutterBundleInfo`** (experimental: its fields may still change until the distribution target of #551 reads it) is carried by every platform packaging rule (`flutter_linux_bundle`, `flutter_linux_app`, `flutter_windows_bundle`, `flutter_windows_app`, `flutter_web_bundle`, `flutter_web_app`, `flutter_android_app` APK / per-ABI APK / AAB targets, and `flutter_android_aar`). For iOS and macOS (`flutter_ios_app`, `flutter_macos_app`, `ios_application`, `macos_application`), pass the app target to `flutter_bundle_info(name, app)` (from `@rules_flutter//flutter:defs.bzl`, `ios.bzl`, or `macos.bzl`) without wrapping the runnable Apple target:

```starlark
# Inside a custom packaging rule:
info = ctx.attr.app[FlutterBundleInfo]
```

| Field | Type | Description |
|---|---|---|
| `platform` | `str` | Target platform: `"android"`, `"ios"`, `"macos"`, `"linux"`, `"windows"`, or `"web"`. |
| `mode` | `str` | Build mode (`"debug"`, `"profile"`, or `"release"`), as in `FlutterApplicationInfo`. |
| `bundle` | `File` | Packaged artifact (directory for Linux/Windows/Web, `.apk`/`.aab`/`.aar` for Android, or Apple `.ipa`/`.zip` archive). |
| `executable_path` | `str` or `None` | Main executable path relative to `bundle`, or `None` when not directly runnable (Android, Web). |
| `app_name`, `application_id` | `str` or `None` | Display/binary name and platform identifier (`application_id` on Android, `bundle_id` on Apple, `gtk_app_id` on Linux). |
| `build_name`, `build_number` | `str` or `File` or `None` | Version string when set at analysis time (flag or attribute), `FlutterApplicationInfo.version_file` (`File`) when resolved in an action, or `None` when unknown. |
| `symbols` | `depset[File]` | Debug symbol artifacts (`.symbols`, Android symbol zips, or Apple `.dSYM` bundles), empty when none. |
| `application` | `FlutterApplicationInfo` or `None` | Underlying `FlutterApplicationInfo`, or `None` when absent (`flutter_web_bundle` or bare Apple targets). |

A test, `//docs:readme_providers_test`, checks that these tables name exactly the providers' fields.

#### App version

An app's version name and build number are, each, the first one set of:

1. the flags `--@rules_flutter//flutter:build_name` and `--@rules_flutter//flutter:build_number`;
2. the application's `build_name` and `build_number`;
3. the `version:` of its pubspec (`1.2.3+4`), read in an action.

What follows this today:

| Output | Follows the flags and attributes |
|---|---|
| `FlutterApplicationInfo.version_file` (`bazel build //:app --output_groups=version`) | Yes: the resolved version, an empty text where none says. |
| `version.json` of Linux and web bundles | Yes, as `flutter build` writes it. |
| `FLUTTER_BUILD_NAME` and `FLUTTER_BUILD_NUMBER` Dart defines (`appBuildName`, `appBuildNumber` of `package:flutter/services.dart`) | Yes, on Flutter 3.47 and later, in every mode and on every platform, web included, as `flutter build` and `flutter run` pass them. A value no source sets is left out. A `flutter_test` passes its own `build_name` and `build_number`, else its pubspec's `version`, as `flutter test` does (not the flags, which `flutter test` does not take), to its own code only, so `appBuildName` of `package:flutter` is `null` there, a known difference from `flutter test` (see [flutter_test](#flutter_test)). Not in `flutter_integration_test`. |
| Android APKs, app bundle, `BuildConfig` (`flutter_android_app`) | Yes: versionCode is the build number (`1000 * n` more in the APK of one ABI with `split_per_abi`), versionName the build name, wherever the app's Gradle file takes `flutter.versionCode` and `flutter.versionName`. A literal there wins, as in a stock build, and the build prints one line when a flag is ignored for it. |
| iOS and macOS `Info.plist` | Yes, as `flutter build ios` and `flutter build macos` set it (below). |
| Windows runner | Not yet: no `.exe` `FILEVERSION` resource embedded (#404, #452); `FLUTTER_BUILD_*` defines still apply. |

So a CI build number set with the flag reaches the app's Dart code, an APK, an app bundle, an IPA and a macOS app:

| Platform | Where the version lands in built outputs |
|---|---|
| Linux | `data/flutter_assets/version.json` (`version`, `build_number`) and `FLUTTER_BUILD_*` Dart defines |
| Web | `version.json` (`version`, `build_number`) and `FLUTTER_BUILD_*` Dart defines |
| iOS | `Info.plist` (`CFBundleShortVersionString`, `CFBundleVersion`) and `FLUTTER_BUILD_*` Dart defines |
| macOS | `Contents/Info.plist` (`CFBundleShortVersionString`, `CFBundleVersion`) and `FLUTTER_BUILD_*` Dart defines |
| Android | APK / app bundle manifest (`versionName`, `versionCode`), `BuildConfig`, and `FLUTTER_BUILD_*` Dart defines |
| Windows | `FLUTTER_BUILD_*` Dart defines only; `.exe` `FILEVERSION` resource awaits #452 |

When the version comes from the pubspec, the version action writes the defines to a file that every compile of the app reads. In a debug build that file is not part of the shared modules' configuration: the modules compile without it, and while every shared module still runs a lightweight version-check/copy action against the app's version defines, only `package:flutter` (whose `appBuildName` reads the two defines) recompiles per app. `FlutterApplicationInfo.build_name_override` and `build_number_override` say only what the flag or attribute set; read `version_file` for the version.

On iOS and macOS, `flutter_ios_app` and `flutter_macos_app` make a public `<name>_version` target from the application, unless you pass `version`. As the Flutter tool does for Apple platforms, it keeps only digits and dots, gives the name three parts (`1.2` is `1.2.0`, `1.2.3-beta+4` is 1.2.3 and 4), and uses the name, without the padding, as the number when there is none (`--build-name=5` alone gives 5.0.0 and 5). The build prints one line when it changes a value. A name or number that is not one to three period-separated integers after that, such as `1.2.3.4`, fails the build, because the App Store refuses it. An app whose pubspec says no version stays at 1.0. If the package already has a target named `<name>_version`, the app's own is `__<name>_version` and the build prints a warning; pass `version` to use yours. `$(FLUTTER_BUILD_NAME)` and `$(FLUTTER_BUILD_NUMBER)` in any key of the app's `Info.plist` get the same values. Give the version target to the app's extensions (see [App extensions](#app-extensions)):

```sh
bazel build //:app_ios --@rules_flutter//flutter:build_number=128   # the app and its extensions get 128
```

Only the application rules (`flutter_application`, `flutter_web_bundle`) read the flags: a test's bundle does not change with them, so a new CI build number runs no `flutter_test` again.

```sh
bazel build //:app_web --@rules_flutter//flutter:build_number=128
bazel build //:android_release_bundle \
  --@rules_flutter//flutter:build_name=1.4.0 \
  --@rules_flutter//flutter:build_number=$CI_NUMBER
```

On Android the build number must be a whole number from 1 to 2100000000 (Google Play's largest
versionCode); the build fails on any other. With `split_per_abi` the APK of one ABI adds `1000 * n`,
so the number must leave room for it: at most 2099996000 when the ABIs include x86_64. Without one the versionCode is 1, and without a build
name the versionName is `1.0`, as in a stock build.

## The dev loop

Bazel builds the app; the stock `flutter` tool installs, launches, reloads, restarts and debugs it.
`flutter_dev` (`tools/flutter_dev`) is the small piece in between: it builds the target, writes the
package config and the links to generated sources that the stock tool and the IDE read, and runs
`flutter run --use-application-binary` or `flutter attach`. Every option other than `--bazel*` is
the stock tool's, so `-d`, `--machine`, `--dart-define` and the IDE plugins work as with
`flutter run`. On iOS and macOS, and with Windows and Linux targets, `flutter_dev` is experimental: it may change in
a minor release ([API stability](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/API-STABILITY.md)).

```sh
bazel run @rules_flutter//tools/flutter_dev -- run --bazel-target=//:my_app_android -d emulator-5554
```

The stock tool must be the Flutter release the rules build with. See
[its README](tools/flutter_dev/README.md) for what it writes into the project, IDE launch
configurations, and a table that maps the old `flutter_bazel` command's flags to their
replacements, and the [IDE guide](docs/ide.md) for full editor setup.

The Bazel half of the loop has two `--config=dev` presets you can combine: rules_dart's `dart/dev.bazelrc`
(`common:dev --watchfs`, which `rules_flutter` consumers already have through `rules_dart`; its measurements are of
Dart edits, and Android edits were not measured with it) and rules_flutter's `flutter/dev.bazelrc`
(`build:dev --strategy=ObjcCompile=local`), which keeps Clang's implicit module cache across `ObjcCompile` actions on
iOS and macOS (5.62 s to 3.44 s on a plugin edit, 41.94 s to 7.78 s on 62 clean pod compiles; keep `--config=dev` out
of CI and remote builds). See [Keeping the Objective-C module cache](docs/ios-build-cache.md#keeping-the-objective-c-module-cache)
and "The edit-loop preset" under "Recommended Bazel settings" in rules_dart's README.

For everything that shortens an edit (the preset, a long-lived Bazel server, `bazel run //:app_install`, hot reload
instead), see [Fast edit loops](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_dart/docs/fast-edit-loops.md).

### IDE setup

Write `.dart_tool/package_config.json`, `.dart_tool/package_graph.json`, and links for generated `.dart` sources (including `flutter_gen_l10n` localizations and `dart_build_runner` outputs) across all Flutter and Dart packages in one pass—without compiling kernels or building an app:

```sh
bazel run @rules_flutter//flutter:ide
```

Pass `--target=//pkgs/my_pkg/...` (repeatable) to scope to specific targets, or `--check` in CI to fail if configs or generated links are stale (`@rules_flutter//flutter:ide.bzl%flutter_ide_files` exposes the underlying aspect). Existing hand-written files in the way are never overwritten.

### Driving the app from a script

Coding agents and end-to-end tests drive a running app through the stock tool's `--machine`
protocol: `flutter_dev run --machine`, then `app.callServiceExtension` with the commands of the
debug agent (`ext.rules_flutter.tap`, `enterText`, `getText`, `waitFor`, `pressKey`, ...),
`app.restart` for hot reload and restart, `device.takeScreenshot` and the `app.log` events. The
agent is an ordinary Dart-only plugin the app depends on in debug,
`@rules_flutter//flutter/debug_agent`; [its README](flutter/debug_agent/README.md) lists every
command and shows how to set it up for an agent.

## Examples

Copy [`examples/flutter_app`](../examples/flutter_app/) as a standalone starting workspace pinned to released `rules_flutter` and `rules_dart` archives (Android, iOS, and web targets, Dart plugin, bundled assets, `l10n.yaml` localization, unit tests, and widget tests).

The `e2e/` directory holds focused test workspaces, each with its own tests:

| Directory | What it shows |
|---|---|
| `e2e/smoke` | The smallest possible toolchain check. |
| `e2e/hello_world` | A minimal app on every platform: kernel, AOT, assets, macOS, iOS, Android, Linux, Windows, and web. |
| `e2e/codegen` | Per-file and aggregate code generation, generated code in dependency packages, and hot reload over generated sources. |
| `e2e/ffi_example` | Native code as Dart Native Assets and as `native_deps`, side by side. |
| `e2e/ffi_plugin_example` | A `flutter_plugin` with a Dart plugin class and `native_deps`. |
| `e2e/plugin_example` | Pub plugins from the hub, and a `flutter_plugin` with a Dart plugin class only. |
| `e2e/macos_example` | A full macOS app with bundle structure checks. |
| `e2e/ios_example` | An iOS app. Requires Xcode. |
| `e2e/android_example` | An Android APK built three ways, with APK content checks. |
| `e2e/linux_example` | A Linux app built three ways, with bundle checks. |
| `e2e/windows_example` | A Windows app built three ways, with bundle checks. |
| `e2e/web_example` | WASM and JavaScript web builds from the project's `web/` directory. |
| `e2e/integration_web` | End-to-end web `flutter_integration_test` running in hermetic `chrome-headless-shell`. |
| `e2e/integration_linux` | End-to-end Linux desktop `flutter_integration_test` with a native C++ plugin running under hermetic `Xvfb` and Mesa `llvmpipe`. |
| `e2e/integration_android` | End-to-end Android `flutter_integration_test` with a Kotlin method-channel plugin running in a hermetic headless Android emulator with KVM. |
| `e2e/integration_ios` | End-to-end iOS simulator `flutter_integration_test` with a Swift method-channel plugin. Requires Xcode; Linux CI builds the portable Dart side only. |
| `e2e/cross_compile_example` | A Linux bundle cross-compiled from macOS. |
| `e2e/multi_window_example` | Multi-window macOS and multi-scene iOS with `FlutterEngineGroup`. |
| `e2e/dual_hub` | Two pub hubs in one workspace that disagree on a package version. |
| `e2e/gazelle` | Gazelle generating `BUILD.bazel` files and `-mode=diff` checks for a Flutter + Dart pub workspace monorepo. |

Open-source apps built every week from the release archives, as a user builds them, with their overlays as worked
migrations: [`real_apps/`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/tree/main/real_apps) (Wonderous for Android and iOS,
DevTools for the web).

[docs/TESTING.md](docs/TESTING.md) describes how the repository itself is tested, including the manual checks that need a display or a device.

## History and thanks

`ai_rules_flutter` started as [aran/rules_flutter](https://github.com/aran/rules_flutter), written by
[Aran Donohue](https://github.com/aran). He designed this rule set and wrote 323 of its commits: the toolchain,
the platform packaging and `flutter.pub` that everything here still builds on.
Thank you, Aran. This project would not exist without your work, and its whole history is kept here with your
name on every one of those commits.

From October 15 to October 28, 2026 the rules were developed in the
[Mivr/rules_flutter](https://github.com/Mivr/rules_flutter) fork. They continue here as a standalone project: every
upstream and fork commit, every tag and every release is in this repository. The fork's closed issues stay where
they are. New issues, releases and the BCR module `ai_rules_flutter` live here. Upstream's own rules continue at
[aran/rules_flutter](https://github.com/aran/rules_flutter). We keep reading upstream and port its ideas with
credit to their authors.

## License

See [LICENSE](LICENSE).
