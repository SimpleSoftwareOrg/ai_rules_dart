# iOS: CocoaPods plugins from the pinned model

An iOS app in CocoaPods mode can build its plugins from a description that CocoaPods writes once, the
*model* (`apple_model.json`): the pin step (`bazel run //:apple_pin`) runs CocoaPods' own installer and
writes down what it computed (each pod's files, header layout, settings, linkage, resources). Bazel
builds from the result, one library per pod. No podspec, Podfile or `Podfile.lock` is read by the rules, and nothing
of CocoaPods runs in a build.

This is opt-in. An app that declares no model builds its plugins' Apple code as before, from their
`flutter.pub` packages.

This page is the build side. How the model is written (the pin step, a `flutter_apple_pin` target
beside the app), checked and what it holds is in [apple-model.md](apple-model.md). To choose between
`apple_model.pin` (CocoaPods), `swiftpm_model` (SwiftPM), or both in mixed mode, see
[the iOS table in the README](../README.md#ios).

## Declaring the model

```python
# MODULE.bazel
apple_model = use_extension("@rules_flutter//flutter:extensions.bzl", "apple_model")
apple_model.pin(model = "//:apple_model.json")
use_repo(apple_model, "apple_model")
```

`apple_model.pin` takes:

| Attribute | |
|---|---|
| `model` | The model, checked in. |
| `lock` | The app's `pubspec.lock`; the one beside the model unless given. The pin is compared with it (see "Errors"). |
| `name` | The hub repository's name, `apple_model` unless given. An app with two Podfiles pins twice under two names. |
| `pin_target` | The name of the pin target in the model's package, `apple_pin` unless given; error messages name it. |

```python
# BUILD.bazel, beside pubspec.yaml and ios/
load("@apple_model//:defs.bzl", "flutter_ios_app")
load("@rules_flutter//flutter:defs.bzl", "flutter_application")

flutter_application(name = "my_app", main = "lib/main.dart", deps = [...])

flutter_ios_app(
    name = "app",
    application = ":my_app",
    bundle_id = "com.example.myapp",
)
```

`flutter_ios_app` of the pin's repository is the macro of `@rules_flutter//flutter:ios.bzl` with one
argument set: `apple_model`, the pin. Every other argument is that macro's. Two differ in their
default, and one is there only with a model:

| Argument | With a model |
|---|---|
| `aggregate` | The aggregate target of the Podfile the app links. `Pods-Runner`, the one of the `Runner` target of a stock project, unless given. |
| `minimum_os_version` | The deployment target of the Podfile (`platform :ios, '15.0'`), which the pods are built for. Another value is an analysis error. |
| `pod_linkage` | Only with a model. Unset, debug builds link the pods as CocoaPods links them and profile and release builds link every pod into the app binary; `"static"` links every pod into the app binary in debug too (for tests, see "Release and profile builds"). |

## What the build does

- **One repository per source of the pin**: an archive by its sha256, a git commit, a hosted plugin
  by the hash pub recorded. A repository is told the labels of the pods its own pods depend on and of
  no other, so adding a plugin fetches what it adds.
- **One library per pod**, named as the pod, in the hub: `@apple_model//:FirebaseCore`. Swift,
  Objective-C and both in one module; resource bundles with their privacy manifests; binary
  frameworks by the linkage CocoaPods read from them. The engine is the pod `Flutter`.
- **A pod's module as its framework has it.** Other pods and the runner import a pod without Swift
  through the module map CocoaPods generated, or through the pod's own (`module_map` of the podspec).
  A pod's own `framework module` (file_picker, image_picker_ios) names headers that Xcode finds in
  the framework's `Headers`: the build puts the map beside the pod's public headers without the word
  `framework`, as CocoaPods writes it for a library, so those headers are found the same way. A map
  that names a header the pod does not make public fails the build and names the pod.
- **C code beside the pod.** An FFI plugin keeps its C files in `src/`, and one file in `ios/Classes`
  includes them (`#include "../../src/x.c"`). For a fetched plugin, the C-family files of every
  directory that its sources include from are inputs of the compile, also where they find a file by a
  `HEADER_SEARCH_PATHS` of the podspec (`${PODS_TARGET_SRCROOT}/../inc`). For a plugin of the workspace,
  that is `src/` beside `ios/`: a file in another place is reported by the compiler as not found.
- **CocoaPods' own linkage in debug.** A pod CocoaPods links dynamically is a framework in the
  app's `Frameworks/` (`@apple_model//:AppAuth.framework`); a pod that declares `static_framework`
  (most plugins) is in the app binary. Profile and release link every pod into the app binary (see
  "Release and profile builds").
- **The flags Xcode passes**: the pod author's settings, the settings of the pod's target in the Pods
  project (a Podfile's `post_install` writes there) and the Pods project's own, per configuration:
  `-c dbg` and `fastbuild` are CocoaPods' Debug, `-c opt` its Release, and with
  `--@rules_flutter//flutter:profile` its Profile.
- **The app's Dart packages bring no Apple code of their own.** `flutter_ios_app` builds the app's
  Dart side in a configuration where a plugin package contributes neither its Apple library nor its
  privacy manifest: the pods are the plugins' native side. The registrant is generated from the
  plugins of the Dart graph, as without a model.

`@apple_model//:defs.bzl` also has `PODS` (every pod of the pin) and `FRAMEWORK_PODS` (the ones linked
as dynamic frameworks), for a `build_test` over every pod.

## Release and profile builds

`-c opt` is a release build and `-c opt --@rules_flutter//flutter:profile` a profile build, for a
device with `--ios_multi_cpus=arm64`:

```sh
bazel build -c opt --ios_multi_cpus=arm64 //:app_device
bazel build -c opt --ios_multi_cpus=arm64 --@rules_flutter//flutter:profile //:app_device
```

What is linked how:

| | Debug | Profile and release |
|---|---|---|
| A pod CocoaPods links dynamically | its own framework in `Frameworks/` | in the app binary |
| The pod of an FFI plugin (`ffiPlugin: true`) | its own framework in `Frameworks/` | its own framework too: Dart opens it by name. For a device it has `UIRequiredDeviceCapabilities = [arm64]`, as stock's |
| A pod that declares `static_framework` | in the app binary | in the app binary |
| A vendored dynamic framework or XCFramework | embedded | embedded (it cannot be linked statically) |
| A vendored static framework (`GoogleMaps`) | in the binary of whoever depends on it | in the app binary |
| A pod's resource bundles and their privacy manifests | inside the pod's framework, or at the app root for a pod in the app binary | at the app root, where code in the app binary finds them, as CocoaPods places them with `use_frameworks! :linkage => :static` |
| The engine | `Flutter.framework`, the JIT engine (simulator) | `Flutter.framework`, the profile or release AOT engine (device) |
| The app's Dart code | `App.framework` with the kernel | `App.framework` with the app's AOT snapshot |

The static shape is the S9 decision for release: one image to load at start, and nothing of a pod
twice. Every pod's library is `alwayslink`, so the link force-loads all of its objects; with
`-dead_strip` what the plugins register at load time stays, because the registrant names each
plugin class and the Objective-C runtime's class lists are kept.

The pods get the per-configuration settings of the model: `POD_CONFIGURATION_RELEASE=1` or
`POD_CONFIGURATION_PROFILE=1`, the Pods project's definitions of that configuration, and Swift with
whole-module optimization. No bitcode flag is passed (Xcode has not built bitcode since Xcode 14).

`NDEBUG` differs from stock. Bazel's `-c opt` defines it for every C, C++ and Objective-C file, so
a pod's C `assert()` is compiled out. Xcode's Release and Profile define no `NDEBUG` for the Pods
project or the runner, so there a failed `assert()` stops the app. `NS_BLOCK_ASSERTIONS=1` (no
`NSAssert`) is the same on both sides. `--copt=-UNDEBUG` gives stock's behaviour back for every
file of the app; it leaves the build's tools alone. `--objccopt=-UNDEBUG` would miss a pod's
plain C files, such as nanopb's. The optimization level differs too: Xcode compiles pods with
`-Os`, Bazel with `-O2`. Here that made the app binary 0.09% larger, so the rules keep Bazel's
level.

**Signing.** rules_apple builds no device bundle without a provisioning profile and signs with the
one it is given, which is the released path of `flutter_ios_app`: `provisioning_profile = ...` (see
the README's "Running on an iOS device"). The bundle `flutter build ios --release
--no-codesign` gives, not signed at all, is rules_apple's `features = ["disable_legacy_signing"]`; a
profile is still required, and rules_apple embeds it as `embedded.mobileprovision`. The rules leave
that file as rules_apple writes it; a bundle signed later needs the real profile in its place. `e2e/ios_pods` builds
`//:app_device` that way with an empty stand-in for the profile, and analyses `//:app_device_signed`,
the same app signed from the profile.

Debug apps keep CocoaPods' own linkage. `pod_linkage = "static"` on the pin's `flutter_ios_app`
gives a debug build the static shape too; it is there for tests (`//:app_static` of
`e2e/ios_pods`): Flutter has no release mode on a simulator, so this is how the release shape
launches there.

Proven in CI (Xcode 26.6, Flutter 3.47.7): `//:app_device` builds and links in release and in
profile. Its bundle embeds no pod framework (this app has no FFI plugin), and each pod's code is in exactly one image. The
classes the registrant names are in the app binary. Every Mach-O is arm64. Against stock's
`--no-codesign` bundle, the bundle has the same privacy manifests and is 5 to 6% smaller.
`//:app_static` launches on the simulator and its plugins answer as stock's do. Besides the pod
frameworks and the bundles moved to the app root, the bundle differs from stock's in these ways:
- The executable is named after the target.
- `Flutter.framework` has no `Headers` or `Modules`.
- `App.framework` is not signed.
- The `embedded.mobileprovision` stand-in is present.
- The resource bundles' `Info.plist` files have no build keys.
- The app's `Info.plist` has the macro's defaults for the versions and `UIDeviceFamily`. Like
  stock's, it has `UIRequiredDeviceCapabilities = [arm64]` unless the app's own `Info.plist`
  declares the key.

Not proven: signing with a real identity, a launch on a device, App Store validation (`altool`,
Transporter) of the bundle.

## Extensions

An iOS app extension (`ios_extension`) can link CocoaPods pods from the app's `apple_model.json`.
`apple_model_hub_targets` emits one `objc_library` for every aggregate target of the Podfile, named
`Pods-<Podfile target>` with `-` joining nested targets. A nested `target 'ShareExtension' do` block
inside `target 'Runner' do` creates `@apple_model//:Pods-Runner-ShareExtension`; a top-level
`target 'ShareExtension' do` block creates `@apple_model//:Pods-ShareExtension`. Individual pods are
also exposed as `@apple_model//:<PodName>`.

`e2e/ios_mixed` has a notification service extension with a pod and a Swift package. Its nightly job
builds it for the simulator and, in release and unsigned, for a device, checks that no class or Swift
type is in two images of one process, and installs and starts the app. The extension itself is not
started. The nested form below, with `inherit! :search_paths`, is unit-tested only
(`//flutter/private/apple_model/tests:plan_test`).

```ruby
# ios/Podfile
platform :ios, '15.0'

target 'Runner' do
  use_frameworks!
  flutter_install_all_ios_pods File.dirname(File.realpath(__FILE__))

  target 'ShareExtension' do
    inherit! :search_paths
    pod 'share_handler_ios_models'
  end
end
```

Run `bazel run //:apple_pin` so `apple_model.json` records `Pods-Runner-ShareExtension`, then link the
aggregate target into the extension's Swift library:

```python
# BUILD.bazel
load("@apple_model//:defs.bzl", "flutter_ios_app")
load("@rules_apple//apple:ios.bzl", "ios_extension")
load("@rules_flutter//flutter:defs.bzl", "flutter_application")
load("@rules_flutter//flutter:ios.bzl", "IOS_MINIMUM_OS_VERSION")
load("@rules_swift//swift:swift.bzl", "swift_library")

flutter_application(
    name = "my_app",
    main = "lib/main.dart",
    pub_packages = "@deps//packages",
    deps = ["@deps//:flutter"],
)

swift_library(
    name = "share_lib",
    srcs = ["ios/ShareExtension/ShareViewController.swift"],
    # Enforce extension-safe Apple APIs when compiling the extension's own Swift code.
    copts = ["-application-extension"],
    module_name = "ShareExtension",
    deps = ["@apple_model//:Pods-Runner-ShareExtension"],
)

ios_extension(
    name = "share",
    bundle_id = "com.example.myapp.ShareExtension",
    families = ["iphone", "ipad"],
    infoplists = ["ios/ShareExtension/Info.plist"],
    minimum_os_version = IOS_MINIMUM_OS_VERSION,
    provisioning_profile = ":share_profile",
    version = ":app_version",
    deps = [":share_lib"],
)

flutter_ios_app(
    name = "app",
    application = ":my_app",
    bundle_id = "com.example.myapp",
    extensions = [":share"],
    provisioning_profile = ":app_profile",
)
```

How extension linking and flags work:

- **Compiler vs. linker flags:** Passing `copts = ["-application-extension"]` on the extension's
  `swift_library` tells `swiftc` to reject app-only APIs (such as `UIApplication.shared`) in your own
  extension code. On the link step, `rules_apple`'s `ios_extension` passes `-fapplication-extension`.
  The pod targets under `@apple_model` are compiled once without `-application-extension` so a pod shared
  by both app and extension is not compiled twice; a pod that calls app-only APIs is not filtered at
  compile time.
- **Shared vs. extension-only pods:** In Release and Profile builds (and Debug with
  `pod_linkage = "static"`), every pod is built with static `alwayslink` libraries, so a pod listed in
  both `Pods-Runner` and `Pods-Runner-ShareExtension` is linked into **both** the app binary and the
  `.appex` binary. A pod listed only inside `target 'ShareExtension' do` stays in
  `@apple_model//:Pods-Runner-ShareExtension` and is not linked into the app's `Runner` binary. In
  Debug, `flutter_ios_app` embeds dynamic pods from `Pods-Runner` into the app's `Frameworks/`,
  whereas extension targets depend on `@apple_model//:Pods-Runner-ShareExtension` (the pods' static
  `alwayslink` libraries; `<pod>.framework` does not set `extension_safe = True`), so both
  extension-only and shared dynamic pods link statically into the `.appex` binary unless explicitly
  wrapped.
- **Deployment targets:** Every aggregate target in `apple_model.json` must share one deployment target.
  If `Runner` and an extension aggregate target declare different deployment targets in `ios/Podfile`,
  pin loading stops with:

  ```
  apple_model: //:apple_model.json: aggregate targets have different deployment targets: Pods-Runner (15.0), Pods-Runner-ShareExtension (16.0); these rules build all pods of a pin for one deployment target. Set one `platform :ios, '<version>'` line in ios/Podfile (and remove or match any per-target `platform :ios` block), then pin again.
  ```

  Once the Podfile uses one deployment target for its pods, `ios_extension` can still set a higher
  `minimum_os_version` for the `.appex` bundle if the extension's own Swift code needs newer Apple APIs.
- **Signing and App Groups:** `ios_extension` is signed in its own target, so `flutter_ios_app`'s
  `provisioning_profile` does not reach extensions. Give each extension its own `provisioning_profile`
  and shared App Group entitlement (`flutter_ios_app` sets up the app side with
  `additional_entitlements`; see [App extensions in the README](../README.md#app-extensions) and `#560`).
- **No Flutter in the extension:** Flutter does not run inside an extension. Keeping the Podfile
  extension block under `inherit! :search_paths` (without calling `flutter_install_all_ios_pods` again)
  avoids pulling the Flutter engine or app plugins into `@apple_model//:Pods-Runner-ShareExtension`.

## Errors

A model that does not match the app stops the build of the app, not the loading of its package (so
the pin step can still run there). A plugin that `pubspec.lock` has at another version than the pin
was written for, or no longer has:

```
apple_model: //:apple_model.json is stale: //:pubspec.lock has other versions of the app's iOS
plugins than it was written for:
  url_launcher_ios 6.4.2 (pubspec.lock has 6.4.3)
Pin again: `bazel run //:apple_pin`.
```

A plugin of the app that the pin does not know (added after the pin):

```
flutter_ios_app: //:app: the pinned model //:apple_model.json is stale: the app's iOS plugin
url_launcher_ios is not in it. The model is written from the app's pubspec.lock and Podfile.
Pin again: `bazel run //:apple_pin`.
```

Of the three things the pin step's `--check` compares (the plugin list, the Podfile's checksum, the
pods' names and versions), a build sees the first: the plugins' versions and git commits where the
hub is made, and their names where the app's Dart graph is analysed. It does not see the Podfile or
`Podfile.lock`: an edited Podfile and a pod at another version are `--check`'s to find.

A plugin that ships no podspec has no pod: CocoaPods skips it and a stock build registers none of
its classes. The build names it and asks for it in `exclude_plugins`.

What the model holds and the rules cannot build stops the pod's library, naming the pod and the
setting:

```
apple_model: pod Foo of //:apple_model.json cannot be built by these rules:
  - the setting OTHER_LDFLAGS of its podspec (pod_target_xcconfig) is not one these rules map
```

`bazel query 'attr(tags, "rdf-unsupported", @apple_model//...)'` lists such pods without building (include `//...`
— e.g. `attr(tags, "rdf-unsupported", @apple_model//... + //...)` — when querying workspace `path:` pods);
a tag `rdf-differs=...` marks a flag known to differ from Xcode's without stopping the build.

## Pods with scripts

Pods whose podspecs declare `script_phases` (for example, build scripts such as `cargokit` / `cargo`,
or plugins such as `super_native_extensions` or `rive_native`), or workspace `path:` and Flutter SDK
pods whose podspecs declare `prepare_command`, are refused by `apple_model` because Bazel builds do
not run CocoaPods shell scripts during analysis or compilation. Pod-target refusals
(`script_phases` and workspace `path:` `prepare_command`) carry the `rdf-unsupported` tag; all
refusals name the pod in the build error (a Flutter SDK `prepare_command` fails at extension load
instead).

Three ways to build such a plugin instead:

- **Use a plugin overlay (`flutter.plugin_overlays`).** Replace the package's generated BUILD file
  with a template in your own overlay root and declare its native library or XCFramework via
  `flutter_plugin(native_deps = [...])` / `dart_code_asset`, or (when building without
  `apple_model`, or linking through `runner_deps` / `additional_deps`)
  `flutter_apple_plugin_library` / `flutter_apple_xcframework_import` paired with `exclude_plugins`
  or `runner_provided_plugins` on `flutter_ios_app`. (In `apple_model` mode, a plugin package's
  `apple_libs`, `ios_libs`, and `apple_privacy_files` are suppressed, and a refused pod in
  `apple_model.json` stays refused until removed from the Podfile and re-pinned. For bundled
  overlay examples addressing other limits, see `ext/` such as `ext/objective_c/9/` or
  `ext/flutter_inappwebview_ios/1/`.) See
  [Plugin overlays](plugin-support.md#plugin-overlays) and
  [Plugin overlays in the README](../README.md#plugin-overlays).
- **Build a Rust library with Bazel (`rules_rust`).** When a pod's script runs `cargokit` / `cargo`
  to compile a Rust crate, build the crate with `rust_shared_library` (or `cc_shared_library`) and
  wire the library through `flutter_plugin(native_deps = [...])` in a `flutter.plugin_overlays`
  overlay or directly in `flutter_application(native_deps = [...])`. See
  [Bundled shared libraries (`native_deps`)](plugin-support.md#bundled-shared-libraries-native_deps),
  [Native code from Bazel](../README.md#native-code-from-bazel), and
  [issue #627](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/627).
- **Use the package's Dart build hook (`hook/build.dart`).** When a package ships a Dart Native
  Assets `hook/build.dart` instead of (or migrating away from) a CocoaPods script phase,
  `rules_flutter` runs the hook through the Dart SDK's `hooks_runner` on macOS and the iOS
  simulator (not yet on iOS devices) and wraps its libraries into frameworks for `flutter_ios_app`.
  See [Packages with build hooks](../README.md#packages-with-build-hooks),
  [Build hook data and network access](plugin-support.md#build-hook-data-and-network-access-hook_data-hook_network),
  and [issue #429](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/429).

## Limits

`apple_model` is **iOS only** — **macOS hybrid is unsupported** (`macos/Podfile` is not supported). See
[the iOS table in the README](../README.md#ios)
to choose between `apple_model.pin`, `swiftpm_model`, or both in mixed mode.

The CocoaPods Specs Registry takes no new versions since 2026-12-02: existing versions still resolve, and a
new version of a pod may come only from git.

**Which plugin and pod sources build:**

- **Hosted plugins** (`pub.dev` or another pub server): **yes**.
- **`path:` plugins inside the app's directory** (with `flutter_ios_plugin_pods()` in their `BUILD.bazel`;
  [setup](apple-model.md#a-plugin-of-the-workspace-path)): **yes**. (`path:` plugins outside the app's
  directory are refused.)
- **Flutter SDK plugins** (`sdk: flutter`, such as `integration_test`, unless their podspec has a
  `prepare_command`; [details](apple-model.md#a-plugin-of-the-flutter-sdk-integration_test)): **yes**.
- **Git plugins** (`git:` in `pubspec.lock`, including `dependency_overrides` to git; fetched once per
  `(url, resolved-ref)` commit without submodules): **yes**.
- **Pods of the app's own directory** (`pod 'LocalKit', :path => 'LocalKit'` in `ios/Podfile`, with
  `flutter_ios_plugin_pods()` in the `BUILD.bazel` beside the podspec;
  [setup](apple-model.md#a-pod-of-the-apps-own-directory)): **yes**. (Outside the app's directory: refused.)

**Refused pod and Podfile features** (refused at extension load or pod-target analysis, naming the pod or
reason; pod-target refusals carry the tag `rdf-unsupported` and
`bazel query 'attr(tags, "rdf-unsupported", @apple_model//...)'` lists them — include `//...`, e.g.
`attr(tags, "rdf-unsupported", @apple_model//... + //...)`, when querying workspace `path:` pods):

- **Podspec features:** `script_phases`, `on_demand_resources`, `prefix_header_file`, podspec `info_plist`
  entries (framework `Info.plist` is generated from `version` with CocoaPods' fixed keys, so pods with
  `features.info_plist` are refused), `prepare_command` on workspace `path:` or Flutter SDK pods, and
  non-Swift/non-C-family source files. (For `script_phases` and `prepare_command`, see
  [Pods with scripts](#pods-with-scripts).)
- **Vendored binaries:** vendored dynamic libraries (`vendored_libraries` / `.dylib`) and XCFrameworks that
  mix static and dynamic slices. (Vendored static libraries, static/dynamic frameworks, and single-linkage
  XCFrameworks are built.)
- **Settings and compiler flags:** `compiler_flags` that differ per file (per subspec), unmapped
  `pod_target_xcconfig` or `user_target_xcconfig` settings, unknown search-path variables, and unsupported
  Swift versions.
- **Targets and configurations:** multiple deployment targets across aggregate targets, and configurations
  other than Debug, Profile, and Release (flavors) when the Podfile gives configurations different pods.

**Unsupported / not-tried Podfile and extension-target features** (not implemented or not tested by
`apple_model`):

- Podspec `app_specs` (CocoaPods aggregate targets for app extensions link via
  `@apple_model//:Pods-<Podfile target>`, see [Extensions](#extensions)),
  private spec repositories (no credentials in the pin container), `use_modular_headers!`, and CocoaPods
  plugins (`plugin 'cocoapods-…'`).

**Verification scope:**

- Debug builds are proven on the simulator. For profile and release device builds, what is proven and what
  is not is at the end of [Release and profile builds](#release-and-profile-builds).
- For pods without `features.info_plist`, the framework and resource-bundle `Info.plist` files are
  generated from `version` rather than reading `generated_info_plist` (matching Xcode's keys and values
  across `e2e/ios_pods`).

## Linux

Nothing Apple runs on Linux, but the whole graph is analysed there: an execution platform for macOS
and a declared Xcode version are enough (`e2e/ios_pods/.bazelrc`, `--config=linux_analysis`).
`bazel build --nobuild` and `bazel aquery` then see every compile and link of the app.
