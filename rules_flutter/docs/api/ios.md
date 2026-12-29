# `@rules_flutter//flutter:ios.bzl`

[API reference](README.md)

Flutter rules for iOS builds.

Two tiers of API:

    Tier 1 — flutter_ios_app (self-contained, recommended):

        load("@rules_flutter//flutter:ios.bzl", "flutter_ios_app")
        load("@rules_flutter//flutter:defs.bzl", "flutter_application")

        flutter_application(name = "my_app", main = "lib/main.dart", deps = [...])

        flutter_ios_app(
            name = "my_app_ios",
            application = ":my_app",
            bundle_id = "com.example.myapp",
        )

    Prerequisites: run `flutter create --platforms=ios .` in your package to
    generate the conventional `ios/Runner/` directory with AppDelegate.swift
    and SceneDelegate.swift.

    Tier 2 — composable rules (advanced, full control):

        load("@rules_flutter//flutter:ios.bzl",
            "IOS_DEFAULT_LAUNCH_STORYBOARD",
            "flutter_ios_engine",
            "flutter_ios_framework_gen",
            "flutter_ios_info_plist_gen",
            "flutter_ios_registrant_gen",
            "flutter_ios_runner_lib_gen")

        flutter_ios_framework_gen(name = "my_framework", application = ":my_app")
        flutter_ios_registrant_gen(name = "my_registrant", application = ":my_app")
        flutter_ios_engine(name = "my_engine")
        flutter_ios_info_plist_gen(name = "my_info_plist", app_name = "My App")

        flutter_ios_runner_lib_gen(
            name = "my_runner",
            registrant = ":my_registrant",
            engine = ":my_engine",
        )

        ios_application(
            name = "my_ios_app",
            bundle_id = "com.example.myapp",
            infoplists = [":my_info_plist"],
            launch_storyboard = IOS_DEFAULT_LAUNCH_STORYBOARD,
            deps = [
                ":my_framework",
                # Frameworks for native assets / `native_deps` dylibs. Leave
                # this out and the app still builds and renders — it just
                # cannot resolve any native asset at runtime.
                ":my_native_frameworks",
                ":my_runner",
            ],
        )

## Contents

- [`apple_model`](#apple_model)
- [`flutter_apple_plugins_aggregator`](#flutter_apple_plugins_aggregator)
- [`flutter_bundle_info`](#flutter_bundle_info)
- [`flutter_ios_framework`](#flutter_ios_framework)
- [`flutter_ios_simulator_debug_app`](#flutter_ios_simulator_debug_app)
- [`flutter_ios_store_check_test`](#flutter_ios_store_check_test)
- [`flutter_symbols_upload`](#flutter_symbols_upload)
- [`ios_sim_debug_app`](#ios_sim_debug_app)
- [`flutter_apple_pin`](#flutter_apple_pin)
- [`flutter_apple_plugin_library`](#flutter_apple_plugin_library)
- [`flutter_apple_xcframework_import`](#flutter_apple_xcframework_import)
- [`flutter_drive_test`](#flutter_drive_test)
- [`flutter_entitlements_merge`](#flutter_entitlements_merge)
- [`flutter_ios_app`](#flutter_ios_app)
- [`flutter_ios_device_debug_app`](#flutter_ios_device_debug_app)
- [`flutter_ios_engine`](#flutter_ios_engine)
- [`flutter_ios_framework_gen`](#flutter_ios_framework_gen)
- [`flutter_ios_info_plist_gen`](#flutter_ios_info_plist_gen)
- [`flutter_ios_native_frameworks_gen`](#flutter_ios_native_frameworks_gen)
- [`flutter_ios_privacy_manifests_gen`](#flutter_ios_privacy_manifests_gen)
- [`flutter_ios_registrant_gen`](#flutter_ios_registrant_gen)
- [`flutter_ios_runner_lib_gen`](#flutter_ios_runner_lib_gen)
- [`flutter_ios_simulator_build`](#flutter_ios_simulator_build)
- [`flutter_ios_simulator_build_test`](#flutter_ios_simulator_build_test)
- [`flutter_ios_xcframeworks`](#flutter_ios_xcframeworks)
- [`flutter_swiftpm_pin`](#flutter_swiftpm_pin)

## `apple_model`

*Module extension* — Re-exported from [`@rules_flutter//flutter:extensions.bzl`](extensions.md#apple_model).

## `flutter_apple_plugins_aggregator`

*Rule*

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_apple_plugins_aggregator")
```

Merges transitive Apple plugin libraries from a flutter_application into a single CcInfo + SwiftInfo target the runner can depend on.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `application` | `LABEL` | Yes | — | A flutter_application target whose transitive deps carry Apple plugin libraries via FlutterApplicationInfo.apple_plugin_libraries. |
| `platform` | `STRING` | Yes | — | Target platform: 'macos' or 'ios'. |
| `exclude_plugins` | `STRING_LIST` | No | `[]` | Pub package names of plugins excluded from the app: their Apple plugin libraries are left out, so nothing builds or links them. A name with no Apple plugin library in the application is no error. |
| `runner_provided_plugins` | `STRING_LIST` | No | `[]` | Pub package names of plugins whose native code the runner provides itself (from its own CocoaPods, for example): their Apple plugin libraries are left out, so nothing builds or links them. The registrant still registers them. A name that is no Apple plugin library of the application is an error. |

## `flutter_bundle_info`

*Rule* — Re-exported from [`@rules_flutter//flutter:defs.bzl`](defs.md#flutter_bundle_info).

## `flutter_ios_framework`

*Rule*

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_ios_framework")
```

Assembles Flutter artifacts into App.framework for iOS (release: AOT binary + assets; debug: assets + kernel).

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `application` | `LABEL` | Yes | — | A flutter_ios_application target providing Flutter compilation outputs. |
| `allow_non_macho` | `STRING_LIST` | No | `[]` | Explicit allow-list of binary or framework names allowed to pass through unpatched when they are not 64-bit or universal Mach-O binaries. A 64-bit or universal Mach-O binary is always patched (and stripped when requested); patch failures are errors even for allowed names. |
| `allow_simulator_aot` | `BOOLEAN` | No | `False` | Allow an AOT snapshot for a simulator slice. Add-to-app xcframeworks set this so their `ios-arm64_x86_64-simulator` framework ships the same AOT snapshot shape as the device slice; ordinary simulator apps leave it false because the JIT-only simulator engine cannot load AOT code. |
| `minimum_os_version` | `STRING` | No | `""` | Minimum iOS deployment target version. Defaults to `IOS_MINIMUM_OS_VERSION` when empty. |
| `split_debug_assets` | `BOOLEAN` | No | `False` | Leave the debug (JIT) flutter_assets out of App.framework and publish it as the `flutter_assets` output group instead, for an app that copies it to the bundle root. Ignored by an AOT build. |

## `flutter_ios_simulator_debug_app`

*Rule*

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_ios_simulator_debug_app")
```

Re-exposes an iOS app built for the simulator in debug (JIT) mode, with the profile build setting cleared.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `app` | `LABEL` | Yes | — | The ios_application to rebuild for the simulator in debug. |

## `flutter_ios_store_check_test`

*Test rule*

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_ios_store_check_test")
```

Checks an iOS app bundle and its source assets for App Store release mistakes.

Inspects the built `.ipa`, `.zip`, or `.app` `Info.plist` and the app's source
icon and launch-image files, reporting one line per problem:

- `bundle_id`: `CFBundleIdentifier` is missing or starts with `com.example`.
- `display_name`: `CFBundleDisplayName` and `CFBundleName` are both missing.
- `version`: `CFBundleShortVersionString` or `CFBundleVersion` is missing (also prints a warning when the version is `1.0` with no own version set).
- `minimum_os_version`: `MinimumOSVersion` is missing.
- `app_icon`: no `app_icons` are set, or any PNG matches the Flutter SDK template icons.
- `icon_size`: an icon PNG's pixel dimensions disagree with its `Contents.json` `size` and `scale`.
- `launch_image`: any PNG in `LaunchImage.imageset` matches the Flutter SDK template launch image.

The `app` target is built in the caller's configuration and never forced onto a
device build, so it runs on simulator builds without a signing identity. Pass
`allow` entries such as `["launch_image"]` to waive individual checks.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `app` | `LABEL` | Yes | — | The iOS app target under test (a `flutter_ios_app`, `ios_application`, `flutter_ios_simulator_build`, or bundle archive). |
| `allow` | `STRING_LIST` | No | `[]` | Checks to skip. Supported entries: `app_icon`, `bundle_id`, `display_name`, `icon_size`, `launch_image`, `minimum_os_version`, `version`. |

## `flutter_symbols_upload`

*Executable rule*

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_symbols_upload")
```

Creates a runnable `bazel run` target that collects an iOS app's `.dSYM` bundles (`--apple_generate_dsym`) and optional Dart symbol files (`split_debug_info = True` / `obfuscate = True`) and invokes a symbol upload tool outside the build.

Run with `bazel run -c opt --apple_generate_dsym //:<name>` (or pass `-- --dry-run` to print the command and every path without uploading). Authentication tokens are never read from `BUILD` files or build actions; they are inherited from the runtime environment when `bazel run` executes. A debug app is refused when the command runs.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `app` | `LABEL` | Yes | — | The `flutter_ios_app` or `ios_application` target whose `.dSYM` bundles (`dsyms` output group) and Dart symbol files (`debug_info` / `obfuscation_map`) are uploaded. |
| `service` | `STRING` | Yes | — | Upload tool preset: `"crashlytics"` (`<tool> -gsp <config> -p ios <dsyms>`), `"sentry"` (`<tool> debug-files upload <paths>`), or `"custom"` (`<tool> <paths>`). |
| `tool` | `LABEL` | Yes | — | Executable label for the symbol uploader (for example `@firebase_ios_sdk//:upload-symbols` or `@sentry//:sentry-cli`). |
| `config` | `LABEL` | No | `None` | Service configuration file (such as `ios/Runner/GoogleService-Info.plist`). Required when `service = "crashlytics"`; optional for `sentry` and `custom`. |

## `ios_sim_debug_app`

*Rule* · **Deprecated**

```starlark
load("@rules_flutter//flutter:ios.bzl", "ios_sim_debug_app")
```

Deprecated. Use `flutter_ios_simulator_debug_app` instead; removed in 2.0.0.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `app` | `LABEL` | Yes | — | The ios_application to rebuild for the simulator in debug. |

## `flutter_apple_pin`

*Macro*

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_apple_pin")

flutter_apple_pin(name = "apple_pin", out = "apple_model.json", **kwargs)
```

`bazel run //:apple_pin`: CocoaPods writes the app's Apple model, once.

Call it in the BUILD file beside the app's `pubspec.yaml`. Running it lets stock CocoaPods install
the app's `ios/Podfile` (resolve, download, generate the Pods project, run the Podfile's hooks) and
writes what CocoaPods computed into `out`: every pod's source with its hash, its files, headers,
resources, binary frameworks and settings, and what the app links and embeds. Check that file in,
with `ios/Podfile`, `ios/Podfile.lock` and the Xcode project as CocoaPods leaves them.

CocoaPods runs in the pin's container when Docker is there, else with the host's Ruby and Bundler
(`--local`), always with the gems of the pin's own `Gemfile.lock`, and never as the `pod` on
`PATH`; Linux and macOS write the same bytes. `flutter pub get` must have run (the Podfile reads
what it writes); a build needs none of this.

`bazel run //:apple_pin -- --check` fails when the committed file is stale (the Podfile, the
plugins or the pods changed), without running CocoaPods; `-- --reproduce` pins again and fails
unless the bytes are the committed ones. See docs/apple-model.md.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | No | `"apple_pin"` | target name; `apple_pin` is what messages name. |
| `out` | No | `"apple_model.json"` | the model file, relative to this package. |
| `**kwargs` | No | — | common attributes (`tags`, `visibility`). |

### Attributes forwarded via `**kwargs`

Forwards common Bazel target attributes (such as `tags` and `visibility`) to the Apple pin executable rule.

## `flutter_apple_plugin_library`

*Macro*

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_apple_plugin_library")

flutter_apple_plugin_library(name, srcs = [], module_name = None, platform = "macos", deps = [], copts = [], objc_copts = [], plugin_defines = [], includes = [], private_includes = [], sdk_frameworks = [], weak_sdk_frameworks = [], sdk_dylibs = [], engine = None, backend = "rules_apple", dep_modules = False, visibility = None, tags = None, **kwargs)
```

Build a Flutter plugin's Apple sources into a swift_library.

Auto-routes `.m`/`.mm` files through an internal `objc_library` and
feeds it into the `swift_library` as a dep. When the plugin has
Objective-C of its own (`.m`/`.mm` sources, or a target of its package
in `deps`), `name` merges the `swift_library` with it, so that `bazel
build` of `name` compiles that code too, as an app's link does.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Target name. Pass to runner deps (or via the aspect-based aggregator that discovers them automatically). |
| `srcs` | No | `[]` | Swift, ObjC, and header source files. |
| `module_name` | No | `None` | Swift module name. Defaults to `name`. |
| `platform` | No | `"macos"` | `"macos"` or `"ios"`. Picks the Flutter framework dep. |
| `deps` | No | `[]` | Additional swift_library / cc_library deps (other plugins), also given to the inner `objc_library` so its sources see their public headers and modules. |
| `copts` | No | `[]` | Additional Swift compile options, also passed to the inner `objc_library` as today. |
| `objc_copts` | No | `[]` | C and ObjC compile options for the inner `objc_library` only, appended after `copts`. They never reach the `swift_library`. |
| `plugin_defines` | No | `[]` | Preprocessor defines for that plugin's Apple libraries, each `NAME` or `NAME=VALUE`. Every entry reaches the C-family compile as `-D<entry>`; only a value-less `NAME` reaches the Swift compile, as `-D<NAME>`, because a Swift condition has no value. |
| `includes` | No | `[]` | Header search paths forwarded to the inner `objc_library`. |
| `private_includes` | No | `[]` | Package-relative header search directories of the plugin's own target (a SwiftPM `.headerSearchPath`). They reach the plugin's C-family compile as `-I` and its Swift compile's Clang importer as `-Xcc -I`, never the plugin's dependents, and the headers under them are inputs of both compiles. A `select()` is accepted; its headers are then not Swift inputs. |
| `sdk_frameworks` | No | `[]` | Apple SDK frameworks to link (e.g. `["AVFoundation"]`). |
| `weak_sdk_frameworks` | No | `[]` | Apple SDK weak frameworks to link (e.g. `["MetricKit"]`). |
| `sdk_dylibs` | No | `[]` | Apple SDK dynamic libraries to link (e.g. `["c++"]`, `["sqlite3"]`). |
| `engine` | No | `None` | Optional override for the Flutter engine framework label. |
| `backend` | No | `"rules_apple"` | Apple bundling backend: `"rules_apple"`, the default and the only one. `"xtool"` was removed in 1.0.0 and fails at analysis. |
| `dep_modules` | No | `False` | Whether the Objective-C sources `@import` modules of `deps` (the SwiftPM packages the plugin links): the compile is then given their module maps (`swiftpm_module_maps.bzl`). |
| `visibility` | No | `None` | Visibility of the generated target; defaults to the package default. |
| `tags` | No | `None` | Bazel tags. Defaults to `["manual"]` so the spoke target is only built when something depends on it. |
| `**kwargs` | No | — | Forwarded to the underlying swift_library. |

### Attributes forwarded via `**kwargs`

Forwards additional Apple library attributes to `@rules_swift//swift:swift.bzl#swift_library` or `objc_library`.

## `flutter_apple_xcframework_import`

*Function*

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_apple_xcframework_import")

flutter_apple_xcframework_import(name, framework, linkage = "static", alwayslink = False, sdk_frameworks = [], weak_sdk_frameworks = [], sdk_dylibs = [])
```

Import one prebuilt `.xcframework` or plain `.framework`.

It picks the `rules_apple` static or dynamic xcframework or framework
import rule from the label's shape and `linkage`. The macro works for
both iOS and macOS.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Name of the target that re-exports the imported framework. |
| `framework` | Yes | — | Label whose files are the one `.xcframework` or `.framework` directory to import. |
| `linkage` | No | `"static"` | `"static"` (default) or `"dynamic"`. |
| `alwayslink` | No | `False` | Link every object file, for SDKs that need `-ObjC` (categories). Only a static `rules_apple` import can carry it. |
| `sdk_frameworks` | No | `[]` | SDK frameworks to link. Only a static `rules_apple` import can carry them. |
| `weak_sdk_frameworks` | No | `[]` | SDK frameworks to link weakly. Only a static `rules_apple` import can carry them. |
| `sdk_dylibs` | No | `[]` | SDK dylibs to link. Only a static `rules_apple` import can carry them. |

## `flutter_drive_test`

*Macro* — Re-exported from [`@rules_flutter//flutter:android.bzl`](android.md#flutter_drive_test).

## `flutter_entitlements_merge`

*Macro*

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_entitlements_merge")

flutter_entitlements_merge(name, additions, base = None, **kwargs)
```

Merges entitlement additions into a base entitlements file.

The `strict-add` arm of `flutter_plist_merge`, and the rule behind the
`additional_entitlements` attribute of `flutter_macos_app` and
`flutter_ios_app`. Use it directly when assembling a `macos_application`
or `ios_application` yourself (Tier 2).

Additions may only *add* keys: a key the base already declares with an
identical value dedupes silently, a different value is a hard error.
That dedupe is what lets one addition file be merged into both
`DebugProfile.entitlements` (which already grants some of what an app
adds) and `Release.entitlements`.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Target name. Pass to `entitlements` on the bundle rule. |
| `additions` | Yes | — | Entitlement plist files to merge in, in order. |
| `base` | No | `None` | The entitlements file to merge into. Omit for an app that ships none (valid on iOS), in which case the additions are the entitlements. May be a `select()`. |
| `**kwargs` | No | — | Additional arguments (e.g. visibility, tags). `tags` defaults to `["manual"]`. |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `flutter_plist_merge`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `mode` | `STRING` | Yes | — | How a key present in both the base and an addition is resolved. See the module docstring. |
| `output_basename` | `STRING` | Yes | — | File name of the merged plist. Apple's rules select behaviour by extension, so the caller names it. |
| `drop_empty_keys` | `STRING_LIST` | No | `[]` | Keys to remove from `base` when their value is an empty string. For the `flutter create` scaffold's own placeholders: the macOS `Info.plist` declares `CFBundleIconFile` as `<string></string>` for Xcode to fill in, and Apple's plisttool refuses that against the value `macos_application` generates from an app icon catalog. A key with a real value is left alone, so a genuine conflict is still reported. |

## `flutter_ios_app`

*Macro*

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_ios_app")

flutter_ios_app(name, application, bundle_id, families = ["iphone", "ipad"], app_name = None, minimum_os_version = None, info_plist = None, info_plist_values = {}, info_plist_value_files = {}, development_language = "en", version = None, launch_storyboard = None, entitlements = None, additional_entitlements = [], provisioning_profile = None, signing = True, app_icons = None, accent_color = None, runner_resources = None, resources = [], runner_deps = [], srcs = None, engine = None, exclude_plugins = [], runner_provided_plugins = [], generated_registrant = True, swift_copts = [], additional_deps = [], allow_non_macho = [], backend = "rules_apple", **kwargs)
```

Builds a Flutter iOS .app bundle from a flutter_application target.

Discovers runner files from the conventional `ios/Runner/` directory
(as generated by `flutter create --platforms=ios .`) and wires up all
internal targets automatically.

Prerequisites — the package must contain:
    - `ios/Runner/**/*.swift` (AppDelegate, SceneDelegate, etc.; `.m`, `.mm`,
      `.c`, `.h`, and `Runner-Bridging-Header.h` under `ios/Runner/` are
      also compiled automatically)
Generate these with: `flutter create --platforms=ios .`

The app's Flutter flavor is the one its `application` was declared with:
`flutter_ios_app` has no `flavor` attribute, and the app's Dart compile
(`-DFLUTTER_APP_FLAVOR`), assets and shaders all come from `application`.
Declare one `flutter_application` per flavor and one `flutter_ios_app` over
each; there is no second way to set the flavor.

Simulator builds need no code signing. Device builds require
`provisioning_profile`: rules_apple adds a provisioning-profile step to
every device build, so without a profile `ios_application` fails at
analysis with "The provisioning_profile attribute must be set for device
builds on this platform (ios)". `signing = False` is refused at analysis
for the same reason. See the README's "Running an iOS example on a physical
device" for how to obtain a profile without an Xcode project.

Non-release builds carry two extra `Info.plist` keys —
`NSBonjourServices` and `NSLocalNetworkUsageDescription` — so the engine
can advertise the Dart VM service over mDNS, matching flutter_tools'
`xcode_backend.dart`. Release builds drop them, which is correct: they
exist for the debugger, not for the app. An app that needs iOS 14+ Local
Network Privacy for *itself* must declare `NSLocalNetworkUsageDescription`
(and its own `NSBonjourServices`) in `ios/Runner/Info.plist`, where it
survives into release; the macro merges the VM service keys into that
plist rather than beside it, so the app's own values win and its Bonjour
service list is preserved.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Target name (Bazel identifier). The runner's Swift module name is derived from it, so it must be a bare Swift identifier. |
| `application` | Yes | — | A `flutter_application` target (required). Its flavor is the iOS app's flavor; declare one `flutter_application` and one `flutter_ios_app` per flavor, as there is no second way to set it. |
| `bundle_id` | Yes | — | CFBundleIdentifier (required — rules_apple constraint). |
| `families` | No | `["iphone", "ipad"]` | Device families. Defaults to `["iphone", "ipad"]`, as `flutter create`'s project (`TARGETED_DEVICE_FAMILY = "1,2"`). `["iphone"]` builds an iPhone-only app, which runs in a small window on iPadOS. The App Store does not let an app that supported iPad drop it later. With `"ipad"` (or a `select()`), the template's 76x76@1x iPad icon is left out of a copy of the icon set, as actool rejects it through rules_apple; see `ipad_app_icon.bzl`. |
| `app_name` | No | `None` | User-facing display name. Defaults to name. The program inside the app has this name too, or `Runner` when `codesign` would not find it: with an accent, in Korean, and so on. `executable_name` sets another one. A `select()` is not checked. |
| `minimum_os_version` | No | `None` | Minimum iOS version. Defaults to `IOS_MINIMUM_OS_VERSION`. |
| `info_plist` | No | `None` | Override conventional ios/Runner/Info.plist. The macro substitutes `$(PRODUCT_MODULE_NAME)` with the runner's module name (unless overridden in `info_plist_values`); an overriding plist that spells `UISceneDelegateClassName` out as `Runner.SceneDelegate` will not find the scene delegate. Keep the `$(PRODUCT_MODULE_NAME)` variable, or write `<name>.SceneDelegate`. A device build adds `UIRequiredDeviceCapabilities = [arm64]`, as Xcode does, unless the plist declares that key; a declared value is kept as it is. |
| `info_plist_values` | No | `{}` | Mapping from `$(VAR)` / `${VAR}` placeholder names to replacement strings applied to `Info.plist` and entitlements files. Values are XML-escaped and cannot contain nested `$(...)` or `${...}` references. Accepts `select()`. |
| `info_plist_value_files` | No | `{}` | Mapping from placeholder variable names to single-file labels whose contents provide the replacement strings (read inside the build action so contents never appear on the command line). Values are embedded in the built app and remote cache, so they are not secrets. |
| `development_language` | No | `"en"` | Replacement for `$(DEVELOPMENT_LANGUAGE)` in `Info.plist`. Defaults to `"en"`. |
| `version` | No | `None` | The bundle's version target (`AppleBundleVersionInfo`, such as an `apple_bundle_version`). Defaults to `<name>_version`, a `flutter_apple_bundle_version` of `application`: the pubspec's `version: 1.2.3+4` gives `CFBundleShortVersionString` 1.2.3 and `CFBundleVersion` 4, as `flutter build` does, and the `--@rules_flutter//flutter:build_name` and `build_number` flags and the application's `build_name` and `build_number` win. Pass the same target to the app's extensions. `$(FLUTTER_BUILD_NAME)` and `$(FLUTTER_BUILD_NUMBER)` in the Info.plist get its values. |
| `launch_storyboard` | No | `None` | Override launch storyboard. Defaults to ios/Runner/Base.lproj/LaunchScreen.storyboard. |
| `entitlements` | No | `None` | Override entitlements wiring. By default the macro auto-discovers `ios/Runner/Runner.entitlements` and forwards it to `ios_application`. Unlike macOS (where flutter create always emits the entitlements files), iOS only ships Runner.entitlements when capabilities are enabled in Xcode; its absence is a valid, capability-less app and the macro ships nothing rather than synthesizing a default. Pass `False` to ship none although the file exists — a device build is signed against a profile, and an entitlement the profile does not grant fails it: `aps-environment`, which Xcode writes when Push is enabled, cannot be granted by a team wildcard profile at all. rules_apple reports that as "uses entitlements with the ... key, but the profile does not have this key", which names the profile and not the file — and the file is in the build because it is on disk, not because anyone named it. |
| `additional_entitlements` | No | `[]` | Entitlement plist files merged into the base entitlements in **every** compilation mode — the additive seam for an app that needs one more `com.apple.security.*` key without taking over `ios/Runner/Runner.entitlements`. A key the base already declares with the same value is deduped; a different value is a hard error naming the key and both files. Works when the app ships no entitlements file at all, in which case the additions become the entitlements. When given as a list, placeholders in each file are substituted using `info_plist_values` / `info_plist_value_files`; a `select()` value is forwarded unmodified to the merge step (wrap selected targets with `flutter_apple_plist_values` if they contain placeholders). |
| `provisioning_profile` | No | `None` | A `.mobileprovision` file (usually a `local_provisioning_profile` target) to sign a device build with. Required for device builds (`--ios_multi_cpus=arm64`) and unused by simulator builds. |
| `signing` | No | `True` | Whether to code sign the bundle. Defaults to `True`, which keeps the `provisioning_profile` requirement for a device build. `False` is refused at analysis: rules_apple's device pipeline always requires a `provisioning_profile`. |
| `app_icons` | No | `None` | The app icon, as the files of an `.appiconset` or of an Icon Composer `.icon` bundle. Defaults to what Xcode takes from the tree `flutter create` writes: `ios/Runner/AppIcon.icon` when that folder exists (Xcode 26 or newer), else `ios/Runner/Assets.xcassets/AppIcon.appiconset`. Other icon sets of the catalog are left out, so that a dev or staging icon does not become an alternate icon of the store app; a catalog with icon sets but no `AppIcon` gives no icon. Each set left out gets a load-time warning that says how to use it. To ship alternate icons, pass every set here with `primary_app_icon`. Pass `[]` to ship no icon. rules_apple refuses an `.appiconset` and a `.icon` bundle together, so name exactly one kind. Every other set of `ios/Runner/Assets.xcassets` (the launch image, images, colours, data) is compiled into `Assets.car` whatever this says; a file of it whose path is also a string in `resources` is taken once. |
| `accent_color` | No | `None` | The name of a colour set in the app's asset catalog to use as the app's accent colour (Xcode's `ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME`, which `flutter create`'s project does not set). Adds `NSAccentColorName` to the Info.plist, as actool's `--accent-color` does. |
| `runner_resources` | No | `None` | The Runner files Xcode copies into the app besides code, plists and the asset catalog. `None` (the default) takes what `ios/Runner` has of `*.lproj/*.strings`, `*.lproj/*.stringsdict`, `*.xcstrings`, `PrivacyInfo.xcprivacy` and `GoogleService-Info.plist`, and warns at load time about other files in a `*.lproj` folder or another sub folder (not the asset catalog, `AppIcon.icon` or `.xcconfig` files). A list takes exactly those files (`[]`: none), such as one `GoogleService-Info.plist` per flavor. `.lproj` folders stay folders; the other files go to the app root. A discovered file is left out when a string in `resources` names a file for the same place in the bundle (the same name, in the same `.lproj` folder), with a warning, so an older BUILD file that lists `ios/config/prod/GoogleService-Info.plist` keeps working. The macro cannot see the files behind a label or a `select()` in `resources`: the same file twice is bundled once, two different files for one place fail the build in rules_apple ("Multiple files would be placed at ..."); set `runner_resources = []` then. |
| `resources` | No | `[]` | Extra resources. Main.storyboard is wired separately, through the runner library, so that ibtool resolves its classes against the runner's module. Resources passed here are compiled against the app target's name instead, which is not a module any target produces — so a storyboard listed here cannot reference the runner's Swift classes (an `@objc` class name works regardless). |
| `runner_deps` | No | `[]` | Extra `swift_library` labels to link into the runner, so the runner's sources can `import` them and the binary carries their code. Added to the generated `__<name>_runner` library's `deps`; `deps` itself is the macro's and cannot be passed through **kwargs. For App Intents, pass the library here *and* to rules_apple's `app_intents` (which passes through **kwargs): `app_intents` only extracts the metadata, it does not link. |
| `srcs` | No | `None` | Override conventional `ios/Runner/**/*.swift` runner sources (also disables automatic Objective-C/bridging discovery under `ios/Runner/`). |
| `engine` | No | `None` | Override default `@flutter_ios_engine//:engine` target. |
| `exclude_plugins` | No | `[]` | Implementing package names to leave out of the app: their native libraries are not compiled, not linked and not registered. A name that is not a native iOS plugin of the application is an error, listing the valid names. Supported on Apple and desktop platforms; the Android registrant always registers every collected native plugin. It only edits a registrant the macro generates, so combining it with `generated_registrant = False` is an analysis error naming both. |
| `runner_provided_plugins` | No | `[]` | Pub package names of plugins whose native code the runner provides itself, from its own CocoaPods for example, in `runner_deps` or `additional_deps`. Their Apple plugin libraries from the pub hub are neither built nor linked; the registrant still registers them. A name that is no iOS plugin library of the application is an error, listing the valid names. |
| `generated_registrant` | No | `True` | Whether the macro generates the Swift plugin registrant and wires it into the app. Defaults to `True`, which is the behaviour every existing app already has. `False` defines no `__<name>_registrant` target and adds no registrant source to the runner: the app supplies its own registrant library through `additional_deps`, as an Objective-C app with an `AppDelegate.m` does. |
| `swift_copts` | No | `[]` | Extra flags for the generated runner `swift_library`, appended after the flags the macro sets itself. Use it for an Objective-C bridging header (`-import-objc-header`) or any other flag the app's own sources need. A file a flag names is given by its path from the workspace root (`"-import-objc-header", "app/Runner-Bridging-Header.h"` for a header in package `app`), and must also be an input of the runner, for example through a target listed in `runner_deps`, because an undeclared input fails the sandbox. `$(execpath ...)` does not expand here: the file is not a prerequisite of the runner's `copts`. |
| `additional_deps` | No | `[]` | Extra labels appended to the final bundle's `deps`, after the runner, `App.framework` and the native frameworks. An `objc_library` that implements the app's own registrant belongs here: it is linked into the app, not into the runner. This is separate from `runner_deps`, which adds libraries the runner's own sources import. |
| `allow_non_macho` | No | `[]` | Explicit allow-list of binary or framework names allowed to pass through unpatched when they are not 64-bit or universal Mach-O binaries. A 64-bit or universal Mach-O binary is always patched (and stripped when requested); patch failures are errors even for allowed names. |
| `backend` | No | `"rules_apple"` | Apple bundling backend: `"rules_apple"`, the default and the only one. `"xtool"` was removed in 1.0.0 and fails at analysis, as do the signing attributes only it read (`zsign`, `certificate`, `certificate_password`, `certificate_password_env`, `certificate_password_file`). |
| `**kwargs` | No | — | Passed through to `ios_application`. The macro sets `bundle_id`, `bundle_name`, `entitlements`, `families`, `minimum_os_version`, `infoplists`, `version`, `launch_storyboard`, `resources`, `provisioning_profile`, `app_icons`, `deps` and `tags` itself, so passing any of those here is a duplicate-keyword error — use the named parameter instead. |

### Attributes forwarded via `**kwargs`

Forwards additional `@rules_apple` bundle attributes to `@rules_apple//apple:ios.bzl#ios_application` (after macro validation).

## `flutter_ios_device_debug_app`

*Macro* · **Experimental**

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_ios_device_debug_app")

flutter_ios_device_debug_app(name, app, **kwargs)
```

Experimental. An iOS app built for an iPhone or iPad in debug (JIT) mode, for `flutter_dev`.

It sets `-c dbg` and `--ios_multi_cpus=arm64` for the app alone. The command line names neither, so Bazel keeps its
analysis when tests and the app on a phone are built in turn.

The output is no `.ipa` but `<name>.debug_ios_app.zip`, and what ships an app refuses this target: a debug app
starts only from a tool. Its name and its output may change in a minor release.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Name of the target. |
| `app` | Yes | — | The `flutter_ios_app` or `ios_application` to build, with its `provisioning_profile`. |
| `**kwargs` | No | — | Common attributes. `tags` defaults to `["manual"]`, as in `flutter_ios_app`: `bazel build //...` must not need a provisioning profile. |

### Attributes forwarded via `**kwargs`

Forwards common Bazel target attributes (such as `visibility` and `testonly`).

## `flutter_ios_engine`

*Macro*

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_ios_engine")

flutter_ios_engine(name, backend = "rules_apple", **kwargs)
```

Imports the Flutter.xcframework engine, auto-selecting debug or release.

Debug mode (-c dbg): JIT engine for simulator.
Release mode (-c opt / default): AOT engine for device.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Target name. Add to swift_library deps for runner. |
| `backend` | No | `"rules_apple"` | Apple bundling backend: `"rules_apple"`, the default and the only one. `"xtool"` was removed in 1.0.0 and fails at analysis. |
| `**kwargs` | No | — | Additional arguments (e.g. visibility, tags). |

### Attributes forwarded via `**kwargs`

Forwards additional attributes to `@rules_apple//apple:apple.bzl#apple_dynamic_framework_import`.

## `flutter_ios_framework_gen`

*Macro*

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_ios_framework_gen")

flutter_ios_framework_gen(name, application, minimum_os_version = None, **kwargs)
```

Generates App.framework and wraps it as apple_dynamic_framework_import.

Chains: flutter_application → intermediates → framework assembly → import.
The resulting target can be added to ios_application deps directly.

In debug mode (-c dbg), bundle_only=True embeds the framework without
linking (stub binary for rules_apple compatibility, not loaded at runtime).

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Target name. Add to ios_application deps. |
| `application` | Yes | — | A flutter_application target. |
| `minimum_os_version` | No | `None` | Minimum iOS deployment target. Defaults to `IOS_MINIMUM_OS_VERSION`. |
| `**kwargs` | No | — | Additional arguments (e.g. visibility, tags). |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `flutter_ios_framework`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `allow_non_macho` | `STRING_LIST` | No | `[]` | Explicit allow-list of binary or framework names allowed to pass through unpatched when they are not 64-bit or universal Mach-O binaries. A 64-bit or universal Mach-O binary is always patched (and stripped when requested); patch failures are errors even for allowed names. |
| `allow_simulator_aot` | `BOOLEAN` | No | `False` | Allow an AOT snapshot for a simulator slice. Add-to-app xcframeworks set this so their `ios-arm64_x86_64-simulator` framework ships the same AOT snapshot shape as the device slice; ordinary simulator apps leave it false because the JIT-only simulator engine cannot load AOT code. |
| `split_debug_assets` | `BOOLEAN` | No | `False` | Leave the debug (JIT) flutter_assets out of App.framework and publish it as the `flutter_assets` output group instead, for an app that copies it to the bundle root. Ignored by an AOT build. |

## `flutter_ios_info_plist_gen`

*Macro*

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_ios_info_plist_gen")

flutter_ios_info_plist_gen(name, app_name, module_name = "Runner", **kwargs)
```

Generates an iOS Info.plist from the default Bazel template.

The template includes UIApplicationSceneManifest pointing to
MODULE_NAME.SceneDelegate for scene-based lifecycle.

The output is a filegroup that includes the generated plist plus
NSBonjourServices for debug/profile builds (required for mDNS
VM service registration). Pass this target to ios_application
infoplists.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Target name. Pass to ios_application infoplists. |
| `app_name` | Yes | — | Display name (CFBundleDisplayName, CFBundleName). |
| `module_name` | No | `"Runner"` | Swift module name for SceneDelegate lookup. |
| `**kwargs` | No | — | Additional arguments (e.g. visibility, tags). |

### Attributes forwarded via `**kwargs`

Forwards common Bazel target attributes (such as `visibility` and `tags`) to `@bazel_skylib//rules:expand_template.bzl#expand_template`.

## `flutter_ios_native_frameworks_gen`

*Macro*

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_ios_native_frameworks_gen")

flutter_ios_native_frameworks_gen(name, minimum_os_version = "15.0", **kwargs)
```

Wraps native dylibs in .frameworks for iOS bundling. See `flutter_ios_native_frameworks`.

The libraries build hooks built (an iOS simulator app) are the
`hook_frameworks` output group: one tree, `<name>/hook_frameworks/Frameworks`,
whose framework names only the hooks know. `flutter_ios_app` copies it to
the app root; a hand-written `ios_application` does the same with
`structured_resources`:

    native.filegroup(
        name = "my_hook_frameworks",
        srcs = [":my_native_frameworks"],
        output_group = "hook_frameworks",
    )
    apple_resource_group(
        name = "my_hook_frameworks_group",
        structured_resources = [":my_hook_frameworks"],
        strip_structured_resources_prefixes = ["my_native_frameworks/hook_frameworks"],
    )
    # ios_application(..., resources = [":my_hook_frameworks_group"])

and sets `hook_frameworks_embedded = True` here. Without it, a library a
build hook built fails the build, naming the library, so an app can never
build without one and fail only when it loads it.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Name of the target that exposes the `.framework` wrappers of the native dylibs. |
| `minimum_os_version` | No | `"15.0"` | Minimum iOS deployment target. |
| `**kwargs` | No | — | Forwarded to the underlying rule. `tags` defaults to `["manual"]` — build via the consuming `ios_application`. |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `flutter_ios_native_frameworks`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `application` | `LABEL` | Yes | — | A flutter_application target providing FlutterApplicationInfo. |
| `allow_non_macho` | `STRING_LIST` | No | `[]` | Explicit allow-list of binary or framework names allowed to pass through unpatched when they are not 64-bit or universal Mach-O binaries. A 64-bit or universal Mach-O binary is always patched (and stripped when requested); patch failures are errors even for allowed names. |
| `hook_frameworks_embedded` | `BOOLEAN` | No | `False` | Whether the app copies the `hook_frameworks` output group to its root. When False (the default for a hand-written `ios_application`), a library a build hook built fails the build, naming it, instead of an app that fails when it loads the library. `flutter_ios_app` sets it. |

## `flutter_ios_privacy_manifests_gen`

*Macro*

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_ios_privacy_manifests_gen")

flutter_ios_privacy_manifests_gen(name, **kwargs)
```

Exposes plugin privacy manifests. See `flutter_ios_privacy_manifests`.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Name of the target that exposes the plugins' privacy manifests. |
| `**kwargs` | No | — | Forwarded to the underlying rule. `tags` defaults to `["manual"]` — build via the consuming `ios_application`. |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `flutter_ios_privacy_manifests`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `application` | `LABEL` | Yes | — | A flutter_application target providing FlutterApplicationInfo. |

## `flutter_ios_registrant_gen`

*Macro*

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_ios_registrant_gen")

flutter_ios_registrant_gen(name, language = "swift", exclude_plugins = [], **kwargs)
```

Generates the iOS GeneratedPluginRegistrant. See `flutter_ios_registrant`.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Name of the target that holds the generated iOS `GeneratedPluginRegistrant` sources. |
| `language` | No | `"swift"` | Registrant language: `"swift"` (default) emits GeneratedPluginRegistrant.swift; `"objc"` emits GeneratedPluginRegistrant.h and GeneratedPluginRegistrant.m matching the flutter tool's own template, exposed through the `hdrs` and `srcs` output groups for an objc_library to consume. |
| `exclude_plugins` | No | `[]` | Implementing package names to leave out of the registrant. A name that is not a native iOS plugin of the application is an error, listing the valid names. Supported on Apple and desktop platforms; the Android registrant always registers every collected native plugin. |
| `**kwargs` | No | — | Forwarded to the underlying rule. `tags` defaults to `["manual"]` — build via the consuming `ios_application`. |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `flutter_ios_registrant`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `application` | `LABEL` | Yes | — | A flutter_application target providing FlutterApplicationInfo with plugin metadata. |

## `flutter_ios_runner_lib_gen`

*Macro*

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_ios_runner_lib_gen")

flutter_ios_runner_lib_gen(name, registrant, engine, application = None, module_name = "Runner", backend = "rules_apple", runner_provided_plugins = [], exclude_plugins = [], **kwargs)
```

Generates a swift_library for the default iOS runner.

Uses template AppDelegate.swift and SceneDelegate.swift from rules_flutter.
This replaces `flutter create --platforms=ios` output for users who
don't need custom runner files.

When `application` is set, an internal flutter_apple_plugins_aggregator
target is created and added to the runner's `swift_library.deps` so the
generated registrant's `import <PluginModule>` lines resolve and the
linker pulls in each transitive plugin's static archive.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Target name. Add to ios_application deps. |
| `registrant` | Yes | — | A flutter_ios_registrant_gen target (Swift source). |
| `engine` | Yes | — | A flutter_ios_engine target (Flutter.xcframework). |
| `application` | No | `None` | A flutter_application target. Required to wire pub plugins' iOS Swift modules + link inputs into the runner; optional only for legacy Tier-2 setups with no native plugins. |
| `module_name` | No | `"Runner"` | Swift module name (default "Runner"). |
| `backend` | No | `"rules_apple"` | Apple bundling backend: `"rules_apple"`, the default and the only one. `"xtool"` was removed in 1.0.0 and fails at analysis. |
| `runner_provided_plugins` | No | `[]` | Pub package names of plugins whose native code the runner provides itself: the aggregator leaves their Apple plugin libraries out, so nothing builds or links them. |
| `exclude_plugins` | No | `[]` | Pub package names of plugins excluded from the app: the aggregator leaves their Apple plugin libraries out, so nothing builds or links them. |
| `**kwargs` | No | — | Additional arguments passed to swift_library. |

### Attributes forwarded via `**kwargs`

Forwards additional target attributes to `@rules_swift//swift:swift.bzl#swift_library`.

## `flutter_ios_simulator_build`

*Macro*

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_ios_simulator_build")

flutter_ios_simulator_build(name, targets, **kwargs)
```

Builds iOS apps for the simulator in debug mode, whatever `-c` says.

The simulator engine runs only debug builds, so a simulator app built in
`fastbuild` or `opt` is refused at analysis. This forwards the files of
`targets` built with `-c dbg`, for anything that needs a simulator bundle
under a default `bazel test //...`: a `build_test`, or a test that reads
the bundle through `data`. The files keep their runfiles paths.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Name of the target that forwards the files of the debug-built simulator apps. |
| `targets` | Yes | — | `flutter_ios_app` or `ios_application` targets. |
| `**kwargs` | No | — | Common attributes (e.g. `tags`, `testonly`, `visibility`). |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `debug_build`.

## `flutter_ios_simulator_build_test`

*Macro*

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_ios_simulator_build_test")

flutter_ios_simulator_build_test(name, targets, **kwargs)
```

A build test of iOS simulator apps, built with `-c dbg`.

A plain `build_test` of a simulator app fails under
`bazel test -c opt //...`, because the app is refused outside debug mode. See
`flutter_ios_simulator_build`.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Name of the `build_test` target that builds the simulator apps. |
| `targets` | Yes | — | `flutter_ios_app` or `ios_application` targets to build. |
| `**kwargs` | No | — | Passed through to `build_test` (e.g. `tags`, `target_compatible_with`). |

### Attributes forwarded via `**kwargs`

Forwards common test attributes (such as `tags`, `size`, and `visibility`) to `@bazel_skylib//rules:build_test.bzl#build_test`.

## `flutter_ios_xcframeworks`

*Macro* · **Experimental**

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_ios_xcframeworks")

flutter_ios_xcframeworks(name, application = None, minimum_os_version = None, **kwargs)
```

Experimental. Builds the xcframework set an existing Xcode app links (add-to-app).

This is Flutter's documented embedding path: an app that already has an
Xcode project links `App.xcframework`, `Flutter.xcframework`,
`FlutterPluginRegistrant.xcframework` and one xcframework per native plugin,
instead of building an `ios_application` with Bazel.

The target's `DefaultInfo.files` are the xcframework bundle:

- `App.xcframework` with exactly two slices, `ios-arm64/App.framework` and
  `ios-arm64_x86_64-simulator/App.framework`. Both carry an AOT snapshot;
  the simulator slice is universal arm64 + x86_64.
- `Flutter.xcframework`, the pinned release iOS engine. Its files are
  symlinks to that engine, not copies.
- `FlutterPluginRegistrant.xcframework`, a dynamic framework linked from
  the application's generated `GeneratedPluginRegistrant.swift`.
- One `<Plugin>.xcframework` per native iOS plugin in the application's
  transitive graph, named after the plugin's pub package.

The set is a release build whatever `-c` and
`--@rules_flutter//flutter:profile` say.

The layout and every `Info.plist` are written by the rule, so no
`xcodebuild -create-xcframework` runs. Drag the xcframework directories
into the Xcode target's "Frameworks, Libraries, and Embedded Content" and
set them to "Embed & Sign".

Example:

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

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Target name. Its files are the xcframework set; see `docs/ios-add-to-app.md`. |
| `application` | No | `None` | A `flutter_application` target (required). The application's transitive native plugins become xcframeworks. |
| `minimum_os_version` | No | `None` | Minimum iOS deployment target written into every framework plist (`App.framework` keeps its own from the framework rule). Defaults to `IOS_MINIMUM_OS_VERSION`. |
| `**kwargs` | No | — | Common target attributes, for example `visibility`, `tags` or `target_compatible_with`. `tags` defaults to `["manual"]`; the target is macOS-only by default because the AOT slices need a Darwin host. The internal device and simulator targets are always `manual`. |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `flutter_ios_xcframework`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `device_app_framework` | `LABEL` | Yes | — | The device arm64 App.framework target, built through the device transition. |
| `device_registrant` | `LABEL` | Yes | — | The device arm64 linked GeneratedPluginRegistrant dynamic library. |
| `engine` | `LABEL` | Yes | — | The pinned release Flutter.xcframework filegroup. |
| `sim_arm64_app_framework` | `LABEL` | Yes | — | The simulator arm64 App.framework target, built through the simulator transition. |
| `sim_arm64_application` | `LABEL` | Yes | — | The same flutter_application target, read in the simulator arm64 configuration so its simulator plugin archives are selected. |
| `sim_arm64_registrant` | `LABEL` | Yes | — | The simulator arm64 linked GeneratedPluginRegistrant dynamic library. |
| `sim_x64_app_framework` | `LABEL` | Yes | — | The simulator x86_64 App.framework target, built through the simulator transition. |
| `sim_x64_application` | `LABEL` | Yes | — | The same flutter_application target, read in the simulator x86_64 configuration so its simulator plugin archives are selected. |
| `sim_x64_registrant` | `LABEL` | Yes | — | The simulator x86_64 linked GeneratedPluginRegistrant dynamic library. |

## `flutter_swiftpm_pin`

*Macro*

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_swiftpm_pin")

flutter_swiftpm_pin(name = "swiftpm_pin", out = "swiftpm_model.json", host_inputs = [], host_env = [], resolved = None, platform = "ios", extra_products = {}, **kwargs)
```

`bazel run //:swiftpm_pin`: SwiftPM evaluates the app's packages, once.

Call it in the BUILD file beside the app's `pubspec.yaml`. Running it resolves and evaluates the
Swift packages of the plugins that have a `Package.swift` for `platform` (`ios` or `macos`:
`swift package resolve`, `dump-package`, `describe`, `show-dependencies`), merges what they
report, and writes `out`: every package the plugins reach with its source, targets, settings,
dependencies and resources, with no absolute path. Check that file in, with the app's
`Package.resolved`. Needs a Swift toolchain (macOS). An app without the file builds as before;
`swift_package_*` is not touched.

Packages are evaluated in parallel and the result is cached by manifest and revision: pinning
again evaluates nothing, and after one package changed, only that one.

`bazel run //:swiftpm_pin -- --check` fails, naming the first stale file, when a plugin's
`Package.swift`, `Package.resolved`, a `host_inputs` file or `extra_products` changed; when `swift`
is on the host, it also compares `toolchain.swift` with `swift --version` (warning by default,
failing with `--swift-version-check=error`, skipping with `--swift-version-check=off`). See
docs/swiftpm-model.md.

A manifest that reads the host (environment, files outside its package) gives a result that
depends on it. The pin cannot discover that: declare the files in `host_inputs` and the variable
names in `host_env`. A manifest that reads the host without a declaration is not detected.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | No | `"swiftpm_pin"` | target name; `swiftpm_pin` is what messages name. |
| `out` | No | `"swiftpm_model.json"` | the model file, relative to this package. Defaults to `"swiftpm_model.json"` for `platform = "ios"` and `"swiftpm_model_macos.json"` for `platform = "macos"`. |
| `host_inputs` | No | `[]` | files a manifest reads outside its package, `"app:<path>"` (relative to the app) or `"flutter_pub:<plugin>:<path>"`; hashed into the model and by `--check`. |
| `host_env` | No | `[]` | names of the environment variables a manifest reads; recorded in the model. |
| `resolved` | No | `None` | the app's `Package.resolved`, relative to this package; by default the one Xcode writes under `<platform>/Runner.xcworkspace`. |
| `platform` | No | `"ios"` | Apple platform to pin (`"ios"` default, or `"macos"`). |
| `extra_products` | No | `{}` | extra SwiftPM products to resolve, as `{<package identity>: [<product>, ...]}`: from packages that a plugin brings in, or from packages of the app's own Xcode project, which its `Package.resolved` lists. Each product becomes `@<hub>//spm/<identity>:<product>`. |
| `**kwargs` | No | — | common attributes (`tags`, `visibility`). |

### Attributes forwarded via `**kwargs`

Forwards common Bazel target attributes (such as `tags` and `visibility`) to the SwiftPM pin executable rule.
