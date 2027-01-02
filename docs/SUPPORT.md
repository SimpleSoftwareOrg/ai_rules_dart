# Support: versions, hosts and how long they stay

Which versions of Flutter, Dart, Bazel, Xcode, the Android Gradle plugin and the tool JDK `ai_rules_dart` and
`ai_rules_flutter` work with, on which hosts, and for how long. Read this before you choose the rules or plan an
upgrade. The tables are kept equal to the code by a test, `docs/support_test.py`: a pull request that adds or drops a
Flutter line, a Dart version, a default or the lowest Bazel fails until this page says the same.

This page is about versions. What the API of the rules promises from one release to the next is a separate policy.

## The three states

Each row of the version tables below has one of three states:

- **tested**: CI builds and tests it, on every pull request or in the nightly, and a release needs those runs green.
- **listed, not tested**: the rules know it (its checksums are recorded, or nothing refuses it), but no CI job runs
  it. It is expected to work; a bug report is welcome and is fixed like any other, without a promise of when.
- **not supported**: it does not work, or nobody checks that it does. The rules may refuse it.

## Policy

- **Flutter**: the newest stable line and the two before it (today 3.50, 3.47 and 3.44). A new patch of a listed line
  is listed within 7 days of its release, a new stable line within 14 days. An old line goes away only after the
  owner decides it, and the release that drops it says so in its notes. One line may be held at a patch: then its
  newer patches are not listed (today 3.44 is held at 3.44.8, the release its users run).
- **Flutter beta and main channels**: not supported. You can build with one through a custom release
  (`flutter.version`, see [Flutter SDK versions](../rules_flutter/docs/flutter-sdk-versions.md)), at your own risk.
- **Dart**: the Dart of each listed Flutter release, and the newest stable Dart. The default of `rules_dart` is the
  newest listed patch of the newest line, unless the owner says otherwise.
- **Bazel**: 9.x. Bazel 10 is supported once it is released and CI covers it (issue #533). Bazel 8 and older: no.
- **Apple**: the Xcode of the CI's hosted macOS image (written on this page at each release) and the newest stable
  Xcode. The lowest targets are those of the Flutter engine: iOS 15 and macOS 12 for the listed releases.
- **CocoaPods model (`apple_model`)**: stable on iOS and fully supported for all of 1.x, with no end date and new features included (issue #756; e.g. #676, #692). iOS only — macOS hybrid is unsupported (see [CocoaPods model limits](../rules_flutter/docs/ios-pods-from-model.md#limits)).
- **SwiftPM model (`swiftpm_model`)**: stable on iOS and supported for all of 1.x alongside `apple_model` (Flutter's default since 3.44; issue #756). Neither model is recommended over the other: pick by whether SwiftPM is enabled in the app's pubspec.
- **Hybrid iOS (`apple_model` + `swiftpm_model` mixed mode)**: stable (issue #1153). `rules_flutter/e2e/ios_mixed`, an app with plugins, pods and packages of its own, a flavor, two FFI plugins (one of the app's own, and `flutter_pty` from pub.dev) and a notification service extension, is analysed on Linux before each merge. Nightly it is built (simulator, and release for a device, unsigned) and started on the simulator, on Flutter 3.47.7 and 3.50.4. Not tested: a signed build, a start on a device or of a release build, and a profile build with an FFI plugin. The check that no SDK comes from both models is best-effort: a pin names the pods it could not compare.
- **Other Bazel modules**: the lowest versions in
  [rules_flutter/docs/dependencies.md](../rules_flutter/docs/dependencies.md#declared-floors). Each one is a floor a
  consumer can keep; Bazel's version selection picks the highest in the graph.

## Platforms

What you build for, and how much it may change. The same words are used for the API of the rules.

- **stable**: changes only in a major release, with an entry in the upgrade steps.
- **beta**: may change in a minor release, with a release note. Use it, and expect to change your files sometimes.
- **experimental**: may change or go away in any release.

| Target | Level |
|---|---|
| Dart (`rules_dart`): libraries, binaries, tests, pub, analysis, code generation | stable |
| Android apps | stable |
| iOS apps (`apple_model` CocoaPods or `swiftpm_model` SwiftPM) | stable |
| macOS apps with plain plugins | stable |
| Web apps | stable |
| Hybrid iOS apps (`apple_model` + `swiftpm_model` mixed mode) | stable |
| macOS apps with large native packages | beta |
| Linux apps | beta |
| Windows apps | beta |
| Apple-OS build hooks | beta |
| `flutter_dev` on iOS and macOS | experimental |
| Debug apps for iOS simulators, Android, macOS and the web, and their tests on Linux, from a container on a Mac ([`flutter-container`](../rules_flutter/docs/flutter-container.md)) | experimental |
| Add-to-app (Android AARs, iOS xcframeworks) | experimental |

`apple_model` (CocoaPods) is iOS only; macOS hybrid builds are unsupported (see [CocoaPods model limits](../rules_flutter/docs/ios-pods-from-model.md#limits)).

## Versions

### Flutter

| Line | Release | Its Dart | Analyzer engine | State | Note |
|---|---|---|---|---|---|
| 3.50 | 3.50.4 | 3.14.4 | pinned analyzer worker | tested | the newest stable line; `rules_flutter/e2e/other_line` |
| 3.50 | 3.50.3 | 3.14.3 | pinned analyzer worker | tested | the Android build only; `rules_flutter/e2e/android_template` |
| 3.50 | 3.50.1 | 3.14.0 | pinned analyzer worker | tested | `rules_flutter/e2e/pubspec_assets` and the iOS jobs of Flutter Full |
| 3.47 | 3.47.9 | 3.13.7 | pinned analyzer worker | tested | the default |
| 3.47 | 3.47.7 | 3.13.5 | pinned analyzer worker | tested | `rules_flutter/e2e/android_agp8` |
| 3.44 | 3.44.8 | 3.12.2 | stock SDK dart analyze fallback | tested | held at 3.44.8; `rules_flutter/e2e/oldest_line`; iOS builds use the CocoaPods model (`apple_model`) only (`rules_flutter/e2e/ios_path_plugin`) |
| 3.41 and older | | | | not supported | |
| beta, main | | | | not supported | possible as a custom release (`flutter.version`) |

A workspace that names no version gets the default. Pick another listed release with
`flutter.toolchain(flutter_version = "...")` in your root `MODULE.bazel`.

For **Flutter 3.44** (`3.44.8`), iOS builds and tests are supported with the **CocoaPods model (`apple_model`)** only for now (`rules_flutter/e2e/ios_path_plugin`). The SwiftPM model (`swiftpm_model`) is tested on **Flutter 3.47 and 3.50** (`ios_spm_model` on 3.47 and 3.50; `ios_mixed`, `ios_plugin_matrix`, and `ios_spm` on 3.47).

### Dart

| Version | Analyzer engine | State | Note |
|---|---|---|---|
| 3.14.5 | pinned analyzer worker | tested | the default of `rules_dart`; every `rules_dart` test |
| 3.14.4 | pinned analyzer worker | tested | the Dart of Flutter 3.50.4, through `rules_flutter/e2e/other_line` |
| 3.14.3 | pinned analyzer worker | tested | the Dart of Flutter 3.50.3, through `rules_flutter/e2e/android_template` |
| 3.14.2 | pinned analyzer worker | listed, not tested | |
| 3.14.1 | pinned analyzer worker | listed, not tested | |
| 3.14.0 | pinned analyzer worker | tested | the Dart of Flutter 3.50.1, through `rules_flutter/e2e/pubspec_assets` |
| 3.13.7 | pinned analyzer worker | tested | the Dart of Flutter 3.47.9, through every Flutter e2e app that names no version |
| 3.13.5 | pinned analyzer worker | tested | the Dart of Flutter 3.47.7; `rules_dart/e2e/other_sdk` |
| 3.12.2 | stock SDK dart analyze fallback | tested | the Dart of Flutter 3.44.8; `rules_dart/e2e/oldest_sdk` |
| 3.11 and older | | not supported | |
| beta, dev | | not supported | |

#### Analyzer engines and limits

- **Pinned analyzer worker (`3.13`–`3.14`)**: Dart SDKs in the supported range (`ANALYZER_MIN_LANGUAGE_VERSION` to `ANALYZER_MAX_LANGUAGE_VERSION`, currently `3.13`–`3.14`) run `rules_dart`'s pinned `analyzer_summary` worker (`package:analyzer`, vendored `third_party/dart_linter`, and `rules_dart_project_lints`), in both summary mode and `--//dart:analyzer_summaries=false` source mode (except closures holding an unbacked `lib/_embedder.yaml` outside Flutter's `sky_engine`).
- **Stock SDK `dart analyze` fallback (`<= 3.12` and `> 3.14`)**: SDKs outside `3.13`–`3.14` fall back to stock `dart analyze` via `analyze_runner` and print a notice.
- **Analyzer plugins (`plugins:` in `analysis_options.yaml`): not supported.** `dart_analyze` skips analyzer plugins, prints a warning naming the skipped plugins on non-cached executions, and writes the warning to the `.analyzed` report. Because Bazel does not replay passing action stderr on incremental/cached builds, set `fatal_plugins = True` on `dart_analysis_config` in CI to fail builds when `plugins:` is present (or `ignore_plugins = True` to silence the warning).
- **Unknown lint rule names (`linter: rules:`):** unknown lint names emit `undefined_lint` (or `included_file_warning` when introduced via `include:`) at `warning` severity and fail by default under `fatal_warnings = True` (or print and write to `.analyzed` when `fatal_warnings = False`). On `3.13`–`3.14`, lints known to the pinned linter are accepted even if an older SDK in that range lacks them; on stock fallback, only `rules_dart_project_lints` keys are stripped and any other lint the analyzing SDK lacks is reported as `undefined_lint`.

### Bazel

| Version | State | Note |
|---|---|---|
| 9.x at the version in `rules_dart/.bazelversion` and `rules_flutter/.bazelversion` | tested | every CI job |
| Other 9.x releases, 9.0.0 and newer | listed, not tested | `bazel_compatibility` in both `MODULE.bazel` files |
| 10 (release candidates) | not supported | the nightly runs the `rules_dart` tests on `last_rc`, never blocking |
| 8 and older | not supported | Bazel refuses the modules |

On Windows, use Bazel 9.4.0 or later: earlier versions can lose the last lines of a failed test's log. The result is
right ([#1660](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1660)).

### Apple

Checked on 2026-12-15; written again at each release.

| Version | State | Note |
|---|---|---|
| Xcode 26.6 | tested | the default Xcode of the hosted `macos-latest` image (`macos-26-arm64`) |
| Xcode 27.3 | listed, not tested | the newest stable Xcode; also built by `main`'s macOS jobs on the self-hosted Mac when it is online |
| Other Xcode releases | listed, not tested | `rules_apple` and `rules_swift` decide which they accept |
| Lowest iOS: 15.0 | tested | what the pinned engine is built for (`LC_BUILD_VERSION` of `Flutter.framework`) |
| Lowest macOS: 12.0 | tested | the same, `FlutterMacOS.framework` |

### Android

The Android Gradle plugin (AGP) is the one an app's pinned Gradle model names. The tested versions of each Flutter
line are those that the pins of its e2e apps name, one range per AGP major: plugin 8 and plugin 9 are separate
(the build tools are compiled against the libraries of the plugin the pin names, so a major is not interchangeable).
Between the stock floor and the tested versions, a release is listed, not tested; below the floor the Flutter Gradle
plugin itself refuses the build, and a pin outside the tested versions makes Bazel print a warning.

| Flutter line | Android Gradle plugin | State | Note |
|---|---|---|---|
| 3.50 | 9.1.1 to 9.3.1 | tested | plugin 9 only; stock floor: AGP 9.1.1, Kotlin 2.4.10. 9.3.1 is its template's (`rules_flutter/e2e/android_template`) |
| 3.47 | 8.11.1 and 9.1.1 | tested | plugin 8 at 8.11.1 alone, the stock floor (`rules_flutter/e2e/android_agp8`: Gradle 8.14, Kotlin 2.2.20, debug and release APKs and the emulator); plugin 9 at 9.1.1, where most e2e apps build. Stock floor: AGP 8.11.1, Kotlin 2.2.20 |
| 3.44 | 9.0.1 | tested | its template's (`rules_flutter/e2e/oldest_line`). Stock floor: AGP 8.6.0, Kotlin 2.0.0 |
| 3.50, plugin 8 | 8.12.0 | not supported | experimental: `rules_flutter/e2e/android_agp812` builds it as an early warning only. It needs `-PskipDependencyChecks=true` and the internal `-Pflutter.internal.agpVersion`, which a later Flutter release can drop |
| Any line, between the stock floor and the tested versions | other releases | listed, not tested | plugin 8 other than 8.11.1 included; a pin warns |

### Tool JDK

The JDK that compiles and runs the Android tools (`android_pin`, R8, the manifest merger, bundletool, `apk_check`). When `--tool_java_runtime_version` is unset (Bazel's default `remotejdk_11`) or older than 17, Android tool targets automatically transition to `remotejdk_17`; settings at `17` or newer are preserved.

| Tool JDK (`--tool_java_runtime_version`) | State | Note |
|---|---|---|
| 25 (`remotejdk_25`) | tested | pinned in this repository's `.bazelrc` and most e2e workspaces |
| 21 to 24 | tested | `21` (`remotejdk_21`) tested on `e2e/android_agp8` and `e2e/android_template` |
| 17 to 20 | tested | `17` (`remotejdk_17`) is the automatic minimum when `.bazelrc` omits JDK flags (`e2e/min_versions`) |
| 16 and older | not supported | AGP and Android tool sources use Java 17 APIs and bytecode (`class version 61`) |

## Hosts

The machine Bazel runs on. Which targets each host can build is in the module READMEs (for example, iOS and macOS
release builds need a macOS host).

| Host | State | Note |
|---|---|---|
| Linux x64 | tested | most CI jobs |
| macOS arm64 | tested | the macOS jobs |
| Windows x64 | tested | the `rules_dart` Windows shards and the `rules_flutter` Windows e2e legs |
| Linux arm64 | listed, not tested | prebuilt tools are released for it; Flutter release and profile apps do not build, see below |
| macOS x64 | listed, not tested | prebuilt tools are released for it; Flutter release and profile apps do not build, see below |
| Windows arm64 | not supported | no Dart SDK of the tables is recorded for it |

On Linux arm64 and macOS x64 hosts, debug apps, web apps, `flutter_test` and `rules_dart`, cross-compiling included,
work (tried once, on 2026-12-24). Release and profile apps stop with `frontend_server_aot.dart.snapshot is not an AOT
snapshot`: the host tools Flutter publishes for these two hosts hold that file for the other CPU.

Flutter publishes no Android release compiler (`gen_snapshot` for `android-*-release` and `android-*-profile`) for
Linux arm64 hosts, so Android release and profile builds need another host, such as Linux x64 or macOS. Debug builds run
Google's x86-64 `aapt2`, so the kernel must emulate x86-64 (binfmt).

## When a version changes

The maintainers' steps are in [RELEASING.md](../RELEASING.md#a-line-is-added-or-dropped): a line is added or dropped
together with this page, and its release note says so.
