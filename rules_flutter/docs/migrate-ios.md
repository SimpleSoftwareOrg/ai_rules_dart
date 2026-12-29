# Migrating an iOS or macOS Xcode project

`flutter_ios_app` reads runner files from `ios/Runner/` and build settings from `BUILD.bazel`. It ignores `ios/Runner.xcodeproj`, `Runner.xcworkspace`, and `.xcconfig` files on purpose so builds stay reproducible without Xcode project state. Any setting you changed from `flutter create`'s defaults must be declared on `flutter_ios_app` or `flutter_application`.

## 1. Xcode settings to `flutter_ios_app` attributes

| In Xcode | In Bazel (`flutter_ios_app` unless noted) | Notes & examples |
|---|---|---|
| `PRODUCT_BUNDLE_IDENTIFIER` | `bundle_id` | Required on `flutter_ios_app` (`e2e/hello_world`, `e2e/ios_example`). |
| `PRODUCT_NAME`, `CFBundleDisplayName` | `app_name`, `info_plist_values` | `app_name` sets the `.app` bundle name and `$(PRODUCT_NAME)` (`e2e/hello_world`). If `Info.plist` uses `$(APP_DISPLAY_NAME)` (or another `$(VAR)`), set it in `info_plist_values`; a literal string in `Info.plist` is not rewritten. |
| `IPHONEOS_DEPLOYMENT_TARGET` | `minimum_os_version` | Defaults to `IOS_MINIMUM_OS_VERSION` (`"15.0"`, matching the prebuilt engine; lower values fail analysis). With CocoaPods (`apple_model`), defaults to the Podfile deployment target and fails if overridden to a different value (`e2e/ios_pods`). |
| `TARGETED_DEVICE_FAMILY` (`1,2` / `1` / `2`) | `families` | Defaults to `["iphone", "ipad"]` (`"1,2"`). Set `["iphone"]` for iPhone-only (Tier 2 `ios_application` in `e2e/hello_world` and `e2e/ios_example`). |
| `INFOPLIST_FILE` | `info_plist` | Defaults to `"ios/Runner/Info.plist"`. Keep `$(PRODUCT_MODULE_NAME)` in `UISceneDelegateClassName` so it tracks `<name>Runner` (`flutter/tests:plist_values_test`). |
| `CODE_SIGN_ENTITLEMENTS` | `entitlements`, `additional_entitlements` | Auto-discovers `ios/Runner/Runner.entitlements` when present; pass `entitlements = False` to ship none (e.g. for a wildcard profile). `additional_entitlements` merges extra `.entitlements` plists in every mode (`e2e/ios_example`). |
| `DEVELOPMENT_TEAM`, provisioning profile (`PROVISIONING_PROFILE_SPECIFIER`) | `provisioning_profile` | Usually a `local_provisioning_profile` in a git-ignored `//device` package (`e2e/ios_example`). Required for device builds (`--ios_multi_cpus=arm64`), unused on simulators. Pick a keychain identity with `--@rules_apple//apple/build_settings:signing_certificate_name`. |
| `ASSETCATALOG_COMPILER_APPICON_NAME` | `app_icons` | Defaults to `ios/Runner/AppIcon.icon` (Xcode 26+) or `ios/Runner/Assets.xcassets/AppIcon.appiconset`. Pass `glob([...])` to override the discovered icon set (e.g. a flavor icon, or excluding unassigned legacy icon files as in `real_apps/wonderous`), `[]` for none (`flutter/tests:flavor_ios_test`), or all sets with `primary_app_icon` for alternate icons. |
| `ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME` | `accent_color` | Names a `.colorset` in `Assets.xcassets` (`NSAccentColorName`; `e2e/hello_world`). |
| `OTHER_SWIFT_FLAGS`, `SWIFT_OBJC_BRIDGING_HEADER` | `swift_copts` | Flags for the runner's `swift_library`. If a flag names a file (such as `"-import-objc-header", "ios/Runner/Runner-Bridging-Header.h"`), include that header's target in `runner_deps` as an input (`e2e/ios_pods`). |
| Own `$(VAR)` / `${VAR}` values (`.xcconfig`, User-Defined settings) | `info_plist_values`, `info_plist_value_files`, `development_language` | Substitutes `$(VAR)` and `${VAR}` placeholders in `Info.plist` and `.entitlements` (`flutter/tests:plist_values_test`). Values are XML-escaped and cannot nest `$(...)`. `development_language` sets `$(DEVELOPMENT_LANGUAGE)` (default `"en"`). For `ios_extension`, use `flutter_apple_plist_values`. |
| Added Swift packages | `runner_deps` | `swift_library` targets imported by the runner (`e2e/ios_example`), or `@deps//spm/<package>:<product>` from `flutter_swiftpm_pin(extra_products = ...)` (`e2e/ios_spm_model` via extension `deps`). Pub plugin Swift/pod deps come from `swiftpm_model` or `apple_model.pin`. |
| App extensions (Widget, Share, Notification Service) | `ios_extension` + `extensions` | Declare `ios_extension` (`@rules_apple//apple:ios.bzl`) and pass it to `extensions` on `flutter_ios_app` (`e2e/ios_example`, `e2e/ios_spm_model`). Share `version = ":<name>_version"` and an App Group. |
| Run Script build phase | `genrule` or `bazel run` target | Xcode build phases do not run. Put build-time generators in a `genrule` feeding `srcs`, `resources`, `runner_resources`, or `info_plist_value_files`; put checked-in code generators behind `bazel run`. (`real_apps/zulip` keeps generated code in git and uses `expand_template` for plists/entitlements and `genrule` for post-build checks.) |
| Files in "Copy Bundle Resources" | `runner_resources`, `resources` | `runner_resources` (`None` default) auto-discovers `*.lproj/*.strings`, `*.lproj/*.stringsdict`, `*.xcstrings`, `PrivacyInfo.xcprivacy`, and `GoogleService-Info.plist` (`e2e/hello_world`). Pass an explicit list (e.g. per-flavor Firebase config) or `[]`; put other files (JSON, audio, non-icon asset sets) in `resources` (`real_apps/zulip`). |
| Version & build number (`FLUTTER_BUILD_NAME`, `FLUTTER_BUILD_NUMBER`, `MARKETING_VERSION`, `CURRENT_PROJECT_VERSION`) | `version` | Defaults to `<name>_version` (`flutter_apple_bundle_version`), reading `--@rules_flutter//flutter:build_name` / `build_number`, `build_name` / `build_number` on `flutter_application`, or `pubspec.yaml`'s `version:` (`e2e/ios_example`, `e2e/ios_spm_model`). Or pass an explicit `apple_bundle_version` (`e2e/hello_world`, `real_apps/wonderous`). |
| Scheme and flavor (`--flavor`, `Debug-<flavor>` / `Release-<flavor>`) | One `flutter_application(flavor = ...)` + one `flutter_ios_app` per flavor | `flutter_ios_app` has no `flavor` attribute; its Dart `FLUTTER_APP_FLAVOR` define and flavored assets come from `application` (`flutter/tests:flavor_ios_test`). Select Debug/Release/Profile via no `-c` (for a real iPhone `-c dbg`), `-c opt`, or `-c opt --@rules_flutter//flutter:profile`. |
| Custom Swift runner files / Objective-C `AppDelegate.m` | `srcs`, `generated_registrant`, `additional_deps` | `srcs` overrides `ios/Runner/*.swift`. An Objective-C registrant (`GeneratedPluginRegistrant.m`) sets `generated_registrant = False` and passes its `objc_library` in `additional_deps` (`e2e/ios_pods`). |

See [the iOS section](../README.md#ios) for SwiftPM vs CocoaPods setup, [App icons](../README.md#app-icons), [Runner files](../README.md#runner-files), and [App extensions](../README.md#app-extensions).

## 2. Example: two flavors (`dev` and `prod`)

Each flavor gets its own `flutter_application` (which sets `-DFLUTTER_APP_FLAVOR` and filters pubspec assets by flavor) and its own `flutter_ios_app`:

```starlark
# BUILD.bazel
load("@rules_flutter//flutter:defs.bzl", "flutter_application", "flutter_library")
load("@rules_flutter//flutter:ios.bzl", "flutter_ios_app")

flutter_library(
    name = "lib",
    package_name = "my_app",
    srcs = glob(["lib/**/*.dart"]),
    deps = ["@deps//:flutter"],
)

flutter_application(
    name = "app_dev",
    package_name = "my_app",
    flavor = "dev",
    main = "lib/main.dart",
    pubspec_srcs = glob(["assets/**"], allow_empty = True),
    deps = [":lib"],
)

flutter_application(
    name = "app_prod",
    package_name = "my_app",
    flavor = "prod",
    main = "lib/main.dart",
    pubspec_srcs = glob(["assets/**"], allow_empty = True),
    deps = [":lib"],
)

flutter_ios_app(
    name = "ios_dev",
    app_icons = glob(["ios/Runner/Assets.xcassets/AppIcon-dev.appiconset/**"]),
    app_name = "MyAppDev",
    application = ":app_dev",
    bundle_id = "com.example.myapp.dev",
    info_plist_values = {"APP_DISPLAY_NAME": "My App Dev"},
    runner_resources = glob(
        [
            "ios/Runner/*.lproj/*.strings",
            "ios/Runner/*.lproj/*.stringsdict",
            "ios/Runner/*.xcstrings",
        ],
        allow_empty = True,
    ) + [
        "ios/Runner/PrivacyInfo.xcprivacy",
        "ios/config/dev/GoogleService-Info.plist",
    ],
)

flutter_ios_app(
    name = "ios_prod",
    app_icons = glob(["ios/Runner/Assets.xcassets/AppIcon.appiconset/**"]),
    app_name = "MyApp",
    application = ":app_prod",
    bundle_id = "com.example.myapp",
    info_plist_values = {"APP_DISPLAY_NAME": "My App"},
    provisioning_profile = "//device:prod_profile",
    runner_resources = glob(
        [
            "ios/Runner/*.lproj/*.strings",
            "ios/Runner/*.lproj/*.stringsdict",
            "ios/Runner/*.xcstrings",
        ],
        allow_empty = True,
    ) + [
        "ios/Runner/PrivacyInfo.xcprivacy",
        "ios/config/prod/GoogleService-Info.plist",
    ],
)
```

For `info_plist_values` to change the home-screen display name, `ios/Runner/Info.plist` must use the placeholder rather than a hardcoded string (if your `Info.plist` has a literal `<string>My App</string>`, replace it with `$(APP_DISPLAY_NAME)` or pass a per-flavor `info_plist`):

```xml
<key>CFBundleDisplayName</key>
<string>$(APP_DISPLAY_NAME)</string>
```

Build either flavor for the simulator (debug, no `-c`) or a device (`-c opt`):

```sh
bazel build --ios_multi_cpus=sim_arm64 //:ios_dev
bazel build -c opt --ios_multi_cpus=arm64 //:ios_prod
```

## 3. Not supported

- **On-demand resources (ODR):** `flutter_ios_app` does not pack Xcode ODR asset tags, and `apple_model` refuses CocoaPods podspecs with `on_demand_resources` ([ios-pods-from-model.md](ios-pods-from-model.md#limits)).
- **Automatically managed signing:** Xcode automatic signing (`CODE_SIGN_STYLE = Automatic` / `-allowProvisioningUpdates`) during a build is not supported. Create or download the provisioning profile ahead of time and pass `provisioning_profile` ([Running on an iOS device](../README.md#running-on-an-ios-device), [ios-release.md](ios-release.md#2-distribution-certificate-and-provisioning-profile)). Unsigned device builds (`signing = False`) are also refused at analysis by `rules_apple`.
- **Objective-C code importing `Runner-Swift.h`:** `flutter_ios_app` compiles `ios/Runner/*.swift` into a private `<name>Runner` Swift module and links `additional_deps` into `ios_application`, so an Objective-C target in `additional_deps` cannot `#import "Runner-Swift.h"`. Swift calling Objective-C works via `"-import-objc-header"` in `swift_copts` plus `runner_deps`, and an Objective-C `AppDelegate.m` / `GeneratedPluginRegistrant.m` works with `generated_registrant = False` and `additional_deps` (`e2e/ios_pods`). If Objective-C code must import Swift runner classes, wire the libraries directly with the [composable Tier 2 rules](../README.md#ios).

## 4. Checking the built `.app` against Xcode

Unpack the `.ipa` Bazel built and point `XCODE_APP` at your stock `flutter build ios` output (`build/ios/iphonesimulator/Runner.app` or `build/ios/iphoneos/Runner.app`):

```sh
mkdir -p /tmp/bazel_app
unzip -q bazel-bin/ios_dev.ipa -d /tmp/bazel_app
BAZEL_APP=$(ls -d /tmp/bazel_app/Payload/*.app)
XCODE_APP=build/ios/iphonesimulator/Runner.app
```

1. **Compare `Info.plist`** (simulator/debug Bazel builds merge Dart VM service `NSBonjourServices` / `NSLocalNetworkUsageDescription` keys into debug builds, just as Xcode's debug script does):

```sh
diff -u \
  <(plutil -convert xml1 -o - "$XCODE_APP/Info.plist") \
  <(plutil -convert xml1 -o - "$BAZEL_APP/Info.plist")
```

2. **Compare entitlements** (debug simulator builds skip code signing by default for speed; set `features = ["-apple.skip_codesign_simulator_bundles"]` on `flutter_ios_app` when checking simulator entitlements, or check a signed device build):

```sh
diff -u \
  <(codesign -d --entitlements - "$XCODE_APP" 2>&1) \
  <(codesign -d --entitlements - "$BAZEL_APP" 2>&1)
```

3. **Compare the bundle file list** (verifies `Assets.car`, `*.lproj`, `GoogleService-Info.plist`, `PrivacyInfo.xcprivacy`, `Frameworks/`, `PlugIns/`, and `flutter_assets/`):

```sh
diff -u \
  <(cd "$XCODE_APP" && find . -maxdepth 3 | sort) \
  <(cd "$BAZEL_APP" && find . -maxdepth 3 | sort)
```

## 5. Differences on macOS (`flutter_macos_app`)

Most attributes on `flutter_macos_app` (`@rules_flutter//flutter:macos.bzl`) match `flutter_ios_app` (`bundle_id`, `app_name`, `info_plist`, `info_plist_values`, `info_plist_value_files`, `development_language`, `version`, `additional_entitlements`, `app_icons`, `accent_color`, `runner_resources`, `resources`, `runner_deps`, `runner_provided_plugins`, `srcs`, `extensions`). Where macOS differs:

- **No `families`:** Desktop macOS has no device family list.
- **`minimum_os_version`:** Defaults to `MACOS_MINIMUM_OS_VERSION` (`"12.0"` instead of `"15.0"`), and also sets `$(MACOSX_DEPLOYMENT_TARGET)` in `Info.plist`.
- **Required `entitlements` pair:** Instead of an optional `Runner.entitlements`, `flutter_macos_app` requires both `macos/Runner/DebugProfile.entitlements` and `macos/Runner/Release.entitlements` unless `entitlements` is overridden, and selects between them by mode (debug and profile, or release). Put capabilities needed in release builds in `additional_entitlements` ([Release builds and permissions](../README.md#release-builds-and-permissions)).
- **`provisioning_profile` and `signing`:** `provisioning_profile` is optional (passed via `**kwargs` to `macos_application` for team signing, as in `e2e/macos_example`), and there is no `signing` attribute (ad-hoc signing works without a profile).
- **`menu_xib` instead of `launch_storyboard`:** Uses `macos/Runner/Base.lproj/MainMenu.xib` by default (substituting `APP_NAME` and `customModule`), with no launch storyboard.
- **No `swift_copts`, `exclude_plugins`, `generated_registrant`, or `additional_deps`:** macOS always generates the Swift registrant and registers every macOS plugin. Pass extra bundle directories with `additional_contents = {"<target>": "Resources"}` (relative to `Contents/`).
- **No CocoaPods model or alternate icons:** CocoaPods (`apple_model`) is iOS-only (macOS uses SwiftPM via `swiftpm_model_macos`), and `macos_application` takes a single `app_icons` set.
- **Output and bundle paths:** `flutter_macos_app` writes `<name>.zip` holding `<app_name>.app`, with runner resources under `Contents/Resources/`, frameworks under `Contents/Frameworks/`, and extensions under `Contents/PlugIns/`.
