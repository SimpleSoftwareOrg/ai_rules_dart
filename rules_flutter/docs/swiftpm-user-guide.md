# iOS plugins with Swift Package Manager: from an app to a build

Stock Flutter builds an iOS app's plugins with Swift Package Manager (SwiftPM) by default. The rules
build the same plugins without running SwiftPM at build time: `bazel run //:swiftpm_pin` lets SwiftPM
evaluate the packages once and writes the result to `swiftpm_model.json`, which you check in, and a build
reads that file. The design is [swiftpm-model.md](swiftpm-model.md) and
[ADR 0008](adr/0008-swiftpm-model-from-pin.md). This page is the way through, for an app that has plugins. See [the iOS table in the README](../README.md#ios)
to choose between `swiftpm_model`, `apple_model.pin` (CocoaPods), or both in mixed mode; each model on its own, and
both together, are stable and supported on iOS for all of 1.x.
Every command below was run, on macOS with Xcode 27.2 and Flutter 3.47.7, on `e2e/ios_spm_model`
(`firebase_core` and `firebase_messaging`); the outputs quoted are what it printed.

## Set it up

1. Have the stock project: `ios/` as `flutter create --platforms=ios .` writes it, and the plugins in
   `pubspec.yaml`. Then `flutter pub get`, which writes `.flutter-plugins-dependencies` and
   `ios/Flutter/ephemeral/Packages/...` (the pin reads both).
2. In `BUILD.bazel` declare the pin next to the app:

   ```starlark
   load("@rules_flutter//flutter:ios.bzl", "flutter_ios_app", "flutter_swiftpm_pin")

   flutter_swiftpm_pin(name = "swiftpm_pin")
   ```

3. In `MODULE.bazel` give the hub the file: `flutter.pub(name = "deps", lock = "//:pubspec.lock",
   swiftpm_model = "//:swiftpm_model.json")`, and `use_repo` the repositories it names (one per package
   source and one per plugin; `e2e/ios_spm_model/MODULE.bazel` is the example).
4. Pin: `bazel run //:swiftpm_pin`. It needs a Swift toolchain (Xcode). It printed
   `swiftpm_pin: evaluated 15, from cache 0 (6.4s)` and wrote `swiftpm_model.json`.
5. Build: `bazel build //:app -c dbg --ios_multi_cpus=sim_arm64`.

## What to commit

`swiftpm_model.json`, `pubspec.lock`, and the app's `Package.resolved`
(`ios/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved`) with `MODULE.bazel` and `BUILD.bazel`.
The model records the hash of `Package.resolved` and of each plugin's `Package.swift`, so `--check` finds a stale model without a Mac.
The checked-in model is canonical JSON: the pin writes it with one-space indentation, and a formatter may
re-indent it. The pin then writes equal data (read as JSON, the checked-in file and a fresh pin of
the same app were equal), and the check reads data, not bytes.

## Which Xcode a pin is valid for

A `swiftpm_model.json` pin is valid for the Xcode (Swift compiler version) recorded in its
`toolchain.swift` field (for example, Xcode 27.2 ships Swift 6.4.2; Xcode 27.3 ships Swift 6.4.4;
Xcode 26.6 ships Swift 6.3.x). Package manifests can branch on `#if compiler(...)` or pick a
different `Package@swift-*.swift` across Swift versions (and `firebase-ios-sdk` branches on
`#if compiler(>=6.4) && canImport(FoundationModels)`), so a pin written on one Xcode is only
guaranteed to match that Swift version.

Both the build and `--check` compare `toolchain.swift` against the host's Swift version when a Swift
toolchain is present:

- **At the build (macOS):** when Bazel analyses an Apple target that reaches a `swiftpm_model.json`,
  it compares `toolchain.swift` against `xcrun swift --version`. By default it prints a `WARNING:`
  when they differ; pass `--@rules_flutter//flutter:swiftpm_swift_version_check=error` to fail the
  build on mismatch, or `--@rules_flutter//flutter:swiftpm_swift_version_check=off` to skip the
  check. Non-Apple targets and Linux hosts skip the comparison.
- **In `--check`:** when `swift` is available on the host, `--check` runs `swift --version` (still
  evaluating no manifests) and compares it with `toolchain.swift`. It warns by default; pass
  `--swift-version-check=error` to fail on mismatch, or `--swift-version-check=off` to skip running
  `swift`. On Linux without `swift` on `PATH`, `--check` skips the comparison and exits 0.

## Is the model current?

`bazel run //:swiftpm_pin -- --check` evaluates no manifests and passes on Linux without Swift. For
the current model (pinned on Xcode 27.2 with Swift 6.4.2) on Linux without `swift` it reports that
the model is current and no host Swift toolchain was compared; when `swift` is present and matches
`toolchain.swift`, it passes with no warning.

After `firebase_core` went from 5.1.0 to 5.2.0 in `pubspec.yaml` and `flutter pub get`, it printed, and
failed:

```
swiftpm_pin: swiftpm_model.json is stale:
  flutter_pub:firebase_core/ios/firebase_core/Package.swift has changed (sha256 is now c688..., the model was pinned from 3be0...)
Pin again and commit the result:
  bazel run //:swiftpm_pin
```

**The build runs part of this check.** The `flutter` extension compares the `version` the model records for each
hosted plugin (the `resolved-ref` for a git one) with `pubspec.lock` while it loads, and fails the build when a
plugin was pinned with another version: `<model label> was pinned with firebase_core 5.1.0, pubspec.lock has 5.2.0.
Run: bazel run //:swiftpm_pin`. It does not read `Package.swift` or `Package.resolved`, and it skips `path:` plugins,
so a change of those, or of a plugin that keeps its version, is still found only by `--check`. Run `--check` where
you run your tests.

## Updating a package

Change the plugin in `pubspec.yaml`, `flutter pub get`, `bazel run //:swiftpm_pin`, check in the model and
the lock, build. Moving `firebase_core` to 5.2.0 alone was refused by SwiftPM, and the pin said so and
wrote nothing:

```
error: Dependencies could not be resolved because 'firebase_core-5.2.0' depends on 'firebase-ios-sdk' 13.2.0
and 'firebase_messaging-17.0.1' depends on 'firebase-ios-sdk' 13.1.1.
```

Moving both plugins (`firebase_messaging` 17.1.0) pinned
(`evaluated 5, from cache 10`: a package whose manifests are unchanged is not evaluated again), checked as
current, and built (32 actions re-run: the packages that changed, and what depends on them).

## App extensions and `extra_products`

An iOS app extension (`ios_extension`) can link SwiftPM products from packages resolved in
`swiftpm_model.json` using the public hub labels `@<hub>//spm/<package identity>:<product>` (for
example `@deps//spm/firebase-ios-sdk:FirebaseMessaging`):

```starlark
swift_library(
    name = "notification_service_lib",
    srcs = ["ios/NotificationService/NotificationService.swift"],
    module_name = "NotificationService",
    deps = ["@deps//spm/firebase-ios-sdk:FirebaseMessaging"],
)
```

When an extension needs a product from a package that a plugin already brings in (for instance,
`firebase_core` brings in `firebase-ios-sdk` while no plugin asks for `FirebaseMessaging`), declare
it on `flutter_swiftpm_pin`:

```starlark
flutter_swiftpm_pin(
    name = "swiftpm_pin",
    extra_products = {"firebase-ios-sdk": ["FirebaseMessaging"]},
)
```

`extra_products` also takes a package of the app's own Xcode project (File > Add Package Dependencies), which no plugin
brings in: Xcode lists it in the app's `Package.resolved`, and the pin takes the version from there. Give the product's
label to `runner_deps` of `flutter_ios_app` when the runner's code imports it:

```starlark
flutter_swiftpm_pin(
    name = "swiftpm_pin",
    extra_products = {"swift-collections": ["DequeModule"]},
)

flutter_ios_app(
    name = "app",
    runner_deps = ["@deps//spm/swift-collections:DequeModule"],
    # ...
)
```

An app that turns Swift Package Manager off for its plugins can have such a package too: the pin then holds only the
packages of `extra_products`. A package from a local directory (`Add Local...`) is not in `Package.resolved`; write a
`swift_library` for it.

Then re-run `bazel run //:swiftpm_pin`. `bazel run //:swiftpm_pin -- --check` reports staleness when
`extra_products` changes, and requesting an unknown product name fails with the package's list of
known products.

- If the extension uses the same `minimum_os_version` as the app, SwiftPM package targets are built
  once and shared (`-fapplication-extension` is passed only on the extension's link action). Raising
  the extension's `minimum_os_version` compiles its dependencies separately for that OS version.
- Resource bundles on SwiftPM targets flow into the extension's `.appex` bundle; dynamic products
  are embedded in the app's `Frameworks/` rather than inside the extension.
- `e2e/ios_spm_model` builds `//:app_with_extension` with a `NotificationService` extension linking
  `@deps//spm/firebase-ios-sdk:FirebaseMessaging`.

## Mixed pods and packages

A plugin with a `Package.swift` for iOS goes to `swiftpm_model.json`; one that has only a podspec goes to
`apple_model.json` ([ios-pods-from-model.md](ios-pods-from-model.md)); an app can have both files, as a
stock app can have both. Give the same `swiftpm_model` to `flutter.pub(...)` and to `apple_model.pin(...)`:
a plugin in the wrong file, or one native library reached through both, then fails the build, through the
pods extension, with the plugin and the fix: [swiftpm-model.md, "Mixed mode"](swiftpm-model.md#mixed-mode-both-models-in-one-app).

### An app in the middle of the move

Flutter splits the plugins itself, and has no choice per plugin: with Swift Package Manager on (the default
since 3.44) a plugin that has a `Package.swift` is a package, also when it has a podspec, and every other one is
a pod. The rules follow that split. What such an app has besides its plugins:

| What the app has | What to write |
|---|---|
| Plugins of both kinds | both files, as above |
| A pod of its own in `ios/Podfile` (`pod 'SwiftyJSON'`) | nothing: `Pods-Runner` holds it, and the runner's code imports it |
| A pod of a directory of the app (`pod 'LocalKit', :path => 'LocalKit'`) | a `BUILD.bazel` beside its podspec: [apple-model.md](apple-model.md#a-pod-of-the-apps-own-directory) |
| A Swift package of its own Xcode project (File > Add Package Dependencies) | its products in `extra_products`, and their labels in `runner_deps`: [below](#app-extensions-and-extra_products) |
| A plugin with both forms that has to stay a pod | stock has no switch for one plugin. Either every plugin stays a pod (`enable-swift-package-manager: false`), or the app takes a copy of the plugin without its `Package.swift` by `path:` |
| A podspec plugin on an SDK that another plugin brings as a package | refused, since the SDK would be linked twice: see the rule below |

To move an app that pins only pods today:

1. Take `enable-swift-package-manager: false` out of `pubspec.yaml`, run `flutter pub get`, and build once with
   stock Flutter (`flutter build ios --simulator --debug`): it adds the generated package to the Xcode project, and
   Xcode writes `Package.resolved`.
2. Call `flutter_swiftpm_pin(name = "swiftpm_pin")`, and give `swiftpm_model = "//:swiftpm_model.json"` to
   `flutter.pub(...)` and to `apple_model.pin(...)`.
3. On a Mac, `bazel run //:swiftpm_pin`. It takes the plugins that have a `Package.swift`, and names those that still
   have pods in `apple_model.json`.
4. `bazel run //:apple_pin`, on a Mac or on Linux: it now leaves those plugins out. Commit both files, both
   `Package.resolved` files and `ios/Podfile.lock`.

Later, when an update gives one more plugin a `Package.swift`: `flutter pub get`, one stock build
(`flutter build ios --simulator --debug`), in which Xcode adds the packages the plugin brings to `Package.resolved`, then
steps 3 and 4 again. A build with the rules before that stops and names the plugin; after `apple_pin` alone it says that
the plugin is in neither model. Do not name it in `exclude_plugins` then: the app would build without its iOS code. When
no plugin and no line of the Podfile needs a pod any more, load `flutter_ios_app` from `@rules_flutter//flutter:ios.bzl`,
and take `apple_model.pin`, `flutter_apple_pin` and `apple_model.json` out.

To go back, or to stay on pods until a plugin is ready, set `enable-swift-package-manager: false` under
`flutter: config:`, take `swiftpm_model` out of both calls, delete `swiftpm_model.json`, and run `flutter pub get` and
`bazel run //:apple_pin`. With that file go the Swift packages of the app's own Xcode project (`extra_products`): bring
those in another way, for example as pods. A plugin that has only a `Package.swift` cannot go back; stock refuses that as well.

### One SDK, one model

**Rule: an SDK comes from exactly one model.** No link-time duplicate-symbol check exists, so hybrid
overlap detection is **best-effort** over the pinned models:

- **How overlaps are detected:** `apple_model.pin(swiftpm_model = ...)` (and `swiftpm_pin`, when an
  adjacent `apple_model.json` is present) compares each pod's normalized `source.git` URL in
  `apple_model.json` against each package's `source.url` in `swiftpm_model.json`, plus `sdk_aliases`
  (a map populated by `swiftpm_pin` for known SwiftPM/CocoaPods pairs whose repository URLs differ or
  where CocoaPods uses an `http` tarball, such as `nanopb`, `leveldb`, `abseil-cpp-binary`, `grpc-binary`,
  or `ios-maps-sdk`).
- **Unchecked pods (`overlap_unchecked` and warnings):** pods without a `git` source (for example, an `http`
  archive like `GoogleMaps`) and without an `sdk_aliases` entry cannot be compared automatically. When
  `apple_model.json` sits beside the model during `swiftpm_pin`, those uncompared pods are recorded in
  `overlap_unchecked`, and both `swiftpm_pin` and `apple_model.pin` print a `WARNING:` naming them so
  you can verify they are not also linked from SwiftPM.

`e2e/ios_mixed` builds such an app on Flutter 3.47 and 3.50 (`firebase_core` from packages, `google_maps_flutter_ios` from
pods, a pod of the Podfile, a pod of the app's directory and a package of the app's Xcode project), for the simulator
and in release for a device, starts it on the simulator and refuses a plugin put in the wrong file. A plugin whose pod has another name than the
plugin is not caught by that comparison.

## What is built

- **Resources of a package's target** go into `<Package>_<Target>.bundle`, as in stock: plain files, localized
  files, privacy manifests, and what stock compiles: asset catalogs, storyboards, `.xib`, `.xcstrings`, Core Data
  models and their mapping models, `.metal` and `.mlmodel`, which `rules_apple` compiles. `e2e/swiftpm_model_reader`
  compares one bundle per compiled kind with what `xcodebuild` puts in it, and `stripe_ios` in
  `e2e/ios_plugin_matrix` is a plugin whose package has asset catalogs.
- **A plugin's own resource bundle and binary targets**, when the plugin's own `Package.swift` declares
  resources (`firebase_messaging` in `e2e/ios_spm_model`) or `.binaryTarget`s (both `url:`+`checksum:` and
  `path:`, static and dynamic; shared dynamic frameworks are embedded once). It needs a model of schema 2
  with `own.binary_targets` written by `swiftpm_pin`; an older schema 2 pin without `own.binary_targets` only
  stops an app whose plugin uses a binary target (with a request to pin again), and a schema 1 model is refused
  with the request to pin again.
- **Binary targets of a package** (`.binaryTarget(url:, checksum:)`), static and dynamic, from the URL and the
  checksum of the manifest. `cloud_firestore` and `sentry_flutter` in the matrix use them.

## What is refused

The message names the package or plugin and the reason. The details are in
[swiftpm-model.md](swiftpm-model.md#resources-slice-5).

The pin refuses, and writes no model, for:

- a build-configuration condition (`.when(configuration: ...)`), or a setting kind the model cannot hold;
- a plugin that reaches a target of a kind the model cannot hold (a macro, a system library);
- a binary target without a `url` (`.binaryTarget(path:)`) in a third-party package, or a plugin binary target
  whose `url`, `checksum`, or `path` is computed with `#if` or environment values;
- a package pinned from a local path, or an absolute path in the output.

The build refuses a package's target, when an app reaches it, for:

- `unsafeFlags`;
- an `.intentdefinition` or `.mlpackage` resource, which `rules_apple` does not compile in a bundle;
- a resource that stock compiles in the same target as a `copy` resource, a `.h` resource, or a localized file
  outside an `.lproj` directory;
- a resource that does not exist, or two resources with one place in the bundle.

A plugin is refused, where an iOS build reaches it, when:

- for a plugin without a `Package.swift` for iOS (or when building without `swiftpm_model`), its podspec declares
  vendored frameworks or libraries; or, for any plugin, its podspec declares resources other than a privacy manifest,
  or has syntax the rules' reader cannot follow. When `swiftpm_model` builds a plugin that has a `Package.swift` for iOS,
  the vendored lines of its podspec are not read.
  When no built-in `ext/` overlay matches (for example, `flutter_inappwebview_ios` 1.x ships a built-in
  `ext/flutter_inappwebview_ios/1/` overlay that compiles its storyboard and wires `OrderedSet` so all
  fourteen plugins in `e2e/ios_plugin_matrix` resolve), the message names the way out, an overlay for
  the plugin's BUILD file (`flutter.plugin_overlays`); a user `flutter.plugin_overlays` entry overrides
  any built-in overlay;
- it has no `Package.swift` (CocoaPods-only) and its podspec declares external `s.dependency` pods while built
  under `swiftpm_model` without `apple_model`: an iOS build fails analysis (`flutter_apple_plugin_unbuildable`)
  and directs you to pin its pods with `apple_model.pin(swiftpm_model = ...)` (and load `flutter_ios_app` from
  `@apple_model//:defs.bzl`, or map it via `flutter.pub(apple_plugin_deps = ...)`);
- its own `Package.swift` declares a package dependency or several targets, and is in a form the rules' reader
  cannot translate: `unsafeFlags`, a build-configuration condition or a setting such as `interoperabilityMode`, for
  example. The plugin's own code is not in the model: the rules read it from the plugin's manifest.

## Limits

- Tested on Flutter 3.47 and 3.50; for Flutter 3.44 (`3.44.8`), iOS builds are supported with the CocoaPods
  model (`apple_model`) only for now ([support policy](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/SUPPORT.md)).

- The app of `e2e/ios_spm_model` builds two of the six plugins of `e2e/ios_spm`
  ([the list](swiftpm-model.md#the-app-has-two-of-the-six-plugins)).
- The pin needs a Mac with Xcode; `--check` evaluates no manifests and passes on Linux without Swift (comparing `toolchain.swift` against `swift --version` when Swift is present).
- A simulator build is one architecture (`--ios_multi_cpus=sim_arm64`); stock's is `x86_64,arm64`.
- Times against stock, and where the rules are slower, are in
  [ai-docs/performance/ios-spm-vs-stock.md](../ai-docs/performance/ios-spm-vs-stock.md).
- The first clean build compiles the Swift worker from source; a disk or remote cache avoids it:
  [ios-build-cache.md](ios-build-cache.md).

## macOS plugins

An app's macOS plugins with a `Package.swift` (in `macos/<name>` or `darwin/<name>`) work the same way
through `platform = "macos"` and `swiftpm_model_macos`:

1. Declare the macOS pin next to `pubspec.yaml` (re-exported from both `@rules_flutter//flutter:macos.bzl` and `ios.bzl`):

   ```starlark
   load("@rules_flutter//flutter:macos.bzl", "flutter_macos_app", "flutter_swiftpm_pin")

   flutter_swiftpm_pin(
       name = "swiftpm_pin_macos",
       platform = "macos",
   )
   ```

2. Wire `swiftpm_model_macos.json` into `MODULE.bazel` (side by side with `swiftpm_model` if the app also builds for iOS):

   ```starlark
   flutter.swiftpm_model(model = "//:swiftpm_model_macos.json")
   flutter.pub(
       name = "deps",
       lock = "//:pubspec.lock",
       swiftpm_model_macos = "//:swiftpm_model_macos.json",
   )
   ```

3. Pin on macOS (`bazel run //:swiftpm_pin_macos`) and check in `swiftpm_model_macos.json` alongside
   `macos/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved`.

How macOS differs from iOS:

- **Side-by-side models:** `swiftpm_model` (iOS) and `swiftpm_model_macos` (macOS) live together on one
  `flutter.pub` hub and resolve each platform's product map independently. A package pinned at the same
  version (sha256) in both models is fetched once.
- **Staleness checks on Linux:** `bazel run //:swiftpm_pin_macos -- --check` reads `.flutter-plugins-dependencies`
  (`plugins.macos`), `macos/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved`, `pubspec.lock`,
  and macOS/darwin manifests without needing Swift or Xcode.
- **Binary targets:** `.xcframework` imports select the `macos-arm64_x86_64` slice; dynamic frameworks
  preserve `Versions/A` / `Versions/Current` symlinks, are placed under `Contents/Frameworks`, and are signed.
- **Resource bundles:** Swift package and plugin (`own`) `.bundle` targets build with macOS
  `Contents/Info.plist` and `Contents/Resources/` layout, compile `.xcassets`/storyboards/`.xib`/`.xcstrings`
  for `macosx`, and land under `Contents/Resources` of the `.app`; generated `Bundle.module` (Swift
  package targets) and `SWIFTPM_MODULE_BUNDLE` (Clang targets) accessors search
  `Bundle.main.resourceURL`, bundle-for-class resources, and next-to-binary fallbacks.
- **Current refusals on macOS:** a plugin without a `Package.swift` whose sources import a CocoaPods
  pod stops the app's build, which names the plugin, the pod and the ways to supply it. The rules build no
  pods for macOS (`#693`); see [plugin-support.md](plugin-support.md#macos).
