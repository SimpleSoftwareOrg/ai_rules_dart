# Releasing an iOS app to TestFlight and the App Store

This page covers building a release iOS app with `rules_flutter`, packaging it
as an `.xcarchive` with dSYMs, and uploading it to TestFlight or App Store
Connect.

> **Validation status.** End-to-end Apple validation, live TestFlight uploads
> (`xcrun altool --upload-app`, Transporter, and Xcode Organizer), and opening
> the archive in Xcode Organizer have **not yet been run against Apple's
> servers or validated by Apple** (tracked in #479 and #422). In CI,
> `e2e/ios_example` builds an `.xcarchive` on macOS using an ad-hoc signing
> identity (`"-"`) and a placeholder profile and verifies its bundle layout,
> dSYMs, and `Info.plist` version.

Every command on this page has `-c opt`. Without `-c` a Flutter app is a debug build, and a build for a device then
stops with an error.

## 1. Configure the app target

A store build reads the version, bundle identifier, app icons, device
families, and release permissions from `flutter_application` and
`flutter_ios_app`:

```starlark
# BUILD.bazel
load("@rules_apple//apple:apple.bzl", "local_provisioning_profile")
load("@rules_apple//apple:xcarchive.bzl", "xcarchive")
load("@rules_flutter//flutter:defs.bzl", "flutter_application")
load("@rules_flutter//flutter:ios.bzl", "flutter_ios_app")

flutter_application(
    name = "my_app",
    main = "lib/main.dart",
    obfuscate = True,
    split_debug_info = True,
    tree_shake_icons = True,
    deps = ["@deps//:flutter"],
)

flutter_ios_app(
    name = "my_app_ios_release",
    application = ":my_app",
    bundle_id = "com.example.myapp",
    families = ["iphone", "ipad"],
    provisioning_profile = "//device:distribution_profile",
)

xcarchive(
    name = "my_app_archive",
    bundle = ":my_app_ios_release",
    tags = ["manual"],
)
```

Key attributes on `flutter_ios_app`:

- **`bundle_id`** (required): Sets `CFBundleIdentifier`. Must match the
  registered App ID in the Apple Developer portal and the provisioning profile.
- **`version`**: Sets `CFBundleShortVersionString` and `CFBundleVersion`. By
  default `flutter_ios_app` creates a `<name>_version` target from
  `flutter_application` (reading `--@rules_flutter//flutter:build_name` /
  `build_number`, the application's `build_name` / `build_number`, or `version:`
  in `pubspec.yaml`, such as `1.2.3+4`). You can also pass an explicit
  `apple_bundle_version` from `@rules_apple//apple:versioning.bzl`. If your app
  has extensions, pass `:<name>_version` (or your `apple_bundle_version`) to
  every extension too so App Store Connect accepts the bundle; see
  [App version](../README.md#app-version) and
  [App extensions](../README.md#app-extensions).
- **`app_icons`**: Auto-discovers `ios/Runner/Assets.xcassets/AppIcon.appiconset`
  (or `ios/Runner/AppIcon.icon` on Xcode 26+). App Store Connect requires a
  1024x1024 icon. To override the discovered icon set, pass the files of an
  `.appiconset` or `.icon` bundle explicitly; see
  [App icons](../README.md#app-icons).
- **`families`**: Defaults to `["iphone", "ipad"]` (`TARGETED_DEVICE_FAMILY =
  "1,2"`). Set `["iphone"]` for an iPhone-only app. Once an app on the App
  Store ships with `"ipad"`, Apple does not allow dropping it in an update.
- **`minimum_os_version`**: Defaults to `"15.0"` (matching the prebuilt Flutter
  engine).
- **`entitlements` / `additional_entitlements`**: Auto-discovers
  `ios/Runner/Runner.entitlements` if present. Every entitlement in the built
  app must be granted by the distribution provisioning profile.
- **Release permissions**: Debug-only keys (`NSBonjourServices` and
  `NSLocalNetworkUsageDescription` for the Dart VM service) are omitted in
  `-c opt`. Any permission the app itself needs in release must be declared in
  `ios/Runner/Info.plist`; see
  [Release builds and permissions](../README.md#release-builds-and-permissions).

## 2. Distribution certificate and provisioning profile

In `flutter build ipa`, `--export-method` (`app-store`, `ad-hoc`, `enterprise`,
or `development`) picks how `xcodebuild -exportArchive` re-signs a generic
archive. In `rules_apple`, **the `provisioning_profile` decides the
distribution method** and replaces `--export-method`:

- **App Store / TestFlight**: Use an **App Store Distribution** provisioning
  profile paired with an **Apple Distribution** certificate in your Keychain.
- **Ad Hoc**: Use an **Ad Hoc Distribution** profile paired with an **Apple
  Distribution** certificate.
- **In-House / Enterprise**: Use an **In-House** distribution profile paired
  with your enterprise distribution certificate.

Keep credentials out of version control in a git-ignored `//device` package
(see [Running on an iOS device](../README.md#running-on-an-ios-device)), or see
[iOS signing on a CI machine](ios-signing-ci.md) for headless macOS keychains,
`select()` by build mode, extensions, `fastlane match`, and API key profile downloads:

```starlark
# device/BUILD.bazel (git-ignored)
load("@rules_apple//apple:apple.bzl", "local_provisioning_profile")

local_provisioning_profile(
    name = "distribution_profile",
    profile_name = "My App AppStore",
    tags = ["manual"],
)
```

Verify the installed profile name and signing identity on the Mac:

```sh
for f in ~/Library/Developer/Xcode/UserData/Provisioning\ Profiles/*.mobileprovision; do
  security cms -D -i "$f" | plutil -extract Name raw -
done

security find-identity -v -p codesigning
```

### What does not work

- **Automatically managed signing** (Xcode's automatic signing /
  `-allowProvisioningUpdates` during the build) is **not supported**. Bazel
  builds hermetically without contacting the Apple Developer portal or
  downloading profiles at build time. Create and install the distribution
  certificate and provisioning profile in advance (manually from the Apple
  Developer portal, via Xcode, or via fastlane `match`).
- **Unsigned device builds (`signing = False`)** are refused at analysis:
  `rules_apple` requires a `provisioning_profile` on every device `ios_application`.

## 3. Build the release `.ipa` and `.xcarchive`

Build the signed `.ipa` for physical iOS `arm64` devices with `-c opt` and
`--apple_generate_dsym`:

```sh
bazel build -c opt --ios_multi_cpus=arm64 --apple_generate_dsym \
  --output_groups=+dsyms //:my_app_ios_release
```

Pass CI build numbers and version names with `--@rules_flutter//flutter:build_name`
and `--@rules_flutter//flutter:build_number`:

```sh
bazel build -c opt --ios_multi_cpus=arm64 --apple_generate_dsym \
  --@rules_flutter//flutter:build_name=1.2.3 \
  --@rules_flutter//flutter:build_number=456 \
  //:my_app_archive
```

What these targets produce:

- `bazel-bin/my_app_ios_release.ipa`: The signed `.ipa` ready for upload via
  `xcrun altool` or Transporter.
- `bazel-bin/my_app_ios_release.xcarchive/`: An Xcode archive directory (named
  `<bundle_name>.xcarchive` from the bundle's `app_name` or `flutter_ios_app`
  target name, not the `xcarchive` target name) with:
  - `Products/Applications/<bundle_name>.app` (signed arm64 AOT app)
  - `dSYMs/` (`<bundle_name>.app.dSYM`, `App.framework.dSYM`,
    `Flutter.framework.dSYM`, and any dynamic plugin or native framework dSYMs)
  - `Info.plist` (archive metadata under `ApplicationProperties`:
    `CFBundleIdentifier`, `CFBundleShortVersionString`, `CFBundleVersion`,
    `SigningIdentity`, and `Team`)

Note that `-c opt` builds require a macOS host and a device architecture
(`--ios_multi_cpus=arm64`); simulator builds are debug-only and refused in
`-c opt`. An archive to ship needs both options: without any option, `xcarchive`
packs the debug app for the simulator and says nothing.

## 4. Upload to TestFlight / App Store Connect

> **Not yet Apple-validated.** The upload paths below follow Apple's standard
> tooling and have not yet been verified in a live App Store Connect /
> TestFlight submission from this repo.

### Option A: `xcrun altool` with an App Store Connect API key

For CLI or CI uploads, create an App Store Connect API key (`.p8`), note its
Key ID and Issuer ID, and place `AuthKey_<KEY_ID>.p8` in
`~/.appstoreconnect/private_keys/` (or `./private_keys/`).

Validate first (optional), then upload the `.ipa`:

```sh
xcrun altool --validate-app --type ios \
  --file bazel-bin/my_app_ios_release.ipa \
  --apiKey <KEY_ID> \
  --apiIssuer <ISSUER_ID>

xcrun altool --upload-app --type ios \
  --file bazel-bin/my_app_ios_release.ipa \
  --apiKey <KEY_ID> \
  --apiIssuer <ISSUER_ID>
```

### Option B: Transporter

Open the **Transporter** app (from the Mac App Store), sign in with your Apple
Developer account, and drag `bazel-bin/my_app_ios_release.ipa` into the window
to verify and deliver it.

### Option C: Xcode Organizer

Open the built `.xcarchive` in Xcode (or copy it into
`~/Library/Developer/Xcode/Archives/`):

```sh
open bazel-bin/my_app_ios_release.xcarchive
```

In Xcode's **Organizer** window (**Window > Organizer**), select the archive
and click **Validate App** or **Distribute App** to upload to TestFlight and
the App Store.

For CI fastlane `upload_to_testflight`, Firebase App Distribution, and build provenance attestations, see [Release pipelines](release-pipelines.md).

## 5. Symbols

Building with `--apple_generate_dsym` produces `.dSYM` bundles for the runner
executable, `App.framework`, `Flutter.framework`, dynamic plugin frameworks,
and native frameworks (`native_deps` / `code_assets`), with stripped shipped
binaries and matching Mach-O UUIDs. `xcarchive` packages those `.dSYM` bundles
into `my_app_ios_release.xcarchive/dSYMs/` automatically.

To [decode Dart stack traces](crash-symbols.md#decode-a-stack-trace-by-hand), also set
`split_debug_info = True` (and `obfuscate = True` if obfuscating) on
`flutter_application` and collect `--output_groups=+debug_info,obfuscation_map`.
See [Symbols and crash reports](../README.md#symbols-and-crash-reports) for the
full details on `atos`, dSYM UUID parity, and Dart `.symbols` outputs.

### Uploading iOS symbols (`flutter_symbols_upload`)

Use `flutter_symbols_upload` from `@rules_flutter//flutter:ios.bzl` to collect
an iOS app's `.dSYM` bundles (`--apple_generate_dsym`) and Dart symbol files
(`split_debug_info = True`) and invoke your symbol upload CLI outside the build:

```starlark
load("@rules_flutter//flutter:ios.bzl", "flutter_symbols_upload")

# Firebase Crashlytics (`upload-symbols -gsp <plist> -p ios <dsyms>`)
flutter_symbols_upload(
    name = "upload_crashlytics",
    app = ":my_app_ios_release",
    config = "ios/Runner/GoogleService-Info.plist",
    service = "crashlytics",
    tool = "@firebase_ios_sdk//:upload-symbols",
)

# Sentry (`sentry-cli debug-files upload <paths>`)
flutter_symbols_upload(
    name = "upload_sentry",
    app = ":my_app_ios_release",
    service = "sentry",
    tool = "@sentry//:sentry-cli",
)

# Custom upload script or binary (`<tool> <paths>`)
flutter_symbols_upload(
    name = "upload_custom",
    app = ":my_app_ios_release",
    service = "custom",
    tool = "//tools:upload_ios_symbols",
)
```

Preview the exact command and paths without uploading, then run the upload in
release mode with dSYM generation enabled:

```sh
bazel run -c opt --ios_multi_cpus=arm64 --apple_generate_dsym //:upload_crashlytics -- --dry-run
bazel run -c opt --ios_multi_cpus=arm64 --apple_generate_dsym //:upload_crashlytics
```

Authentication tokens (such as `SENTRY_AUTH_TOKEN` or
`GOOGLE_APPLICATION_CREDENTIALS`) are read only from your shell or CI runtime
environment when `bazel run` executes — never place tokens in `BUILD.bazel` or
build actions.

Other Xcode **Run Script** build phases translate by what they do: phases that
generate or modify files bundled into the app become a `genrule` (or build rule)
wired into inputs, while post-build steps that talk to an external server (such
as symbol uploads) become a `bazel run` target.

## 6. `flutter build ipa` to Bazel mapping

| `flutter build ipa` option | Bazel equivalent |
|---|---|
| `flutter build ipa` (release default) | `bazel build -c opt --ios_multi_cpus=arm64 --apple_generate_dsym //:my_app_ios_release` |
| `.xcarchive` output (`build/ios/archive/Runner.xcarchive`) | `xcarchive(name = "my_app_archive", bundle = ":my_app_ios_release")` from `@rules_apple//apple:xcarchive.bzl` |
| `--export-method app-store` / `ad-hoc` / `enterprise` / `development` | `provisioning_profile` on `flutter_ios_app` pointing to an App Store / Ad Hoc / In-House / Development `.mobileprovision` (the profile decides the distribution method) |
| `--export-options-plist` | No export step; configure `provisioning_profile`, `entitlements`, `additional_entitlements`, and `--@rules_apple//apple/build_settings:signing_certificate_name` directly |
| `--build-name=<name>` | `--@rules_flutter//flutter:build_name=<name>`, `build_name` on `flutter_application`, or `version:` in `pubspec.yaml` |
| `--build-number=<num>` | `--@rules_flutter//flutter:build_number=<num>`, `build_number` on `flutter_application`, or `version:` in `pubspec.yaml` |
| `--flavor <name>` | One `flutter_application(..., flavor = "<name>")` and one `flutter_ios_app` target per flavor |
| `--obfuscate` | `obfuscate = True` on `flutter_application` |
| `--split-debug-info=<dir>` | `split_debug_info = True` on `flutter_application` (`--output_groups=+debug_info,obfuscation_map`) |
| `--tree-shake-icons` / `--no-tree-shake-icons` | `tree_shake_icons = True` / `False` on `flutter_application` |
| `--dart-define=K=V` | `defines = ["K=V"]` on `flutter_application` |
| `-t` / `--target` | `main = "..."` on `flutter_application` |
| Automatic signing (`-allowProvisioningUpdates`) | Not supported; install the distribution certificate and provisioning profile beforehand |

## CI example

Because CI runners without Apple Developer credentials cannot embed a real
distribution profile, [`e2e/ios_example/BUILD.bazel`](../e2e/ios_example/BUILD.bazel)
builds an `xcarchive` target (`app_release_archive`) with `-c opt`,
`--ios_multi_cpus=arm64`, `--apple_generate_dsym`, and an ad-hoc signing
identity (`--@rules_apple//apple/build_settings:signing_certificate_name=-`),
and checks `Products/Applications/*.app`, `dSYMs/`, and `Info.plist` version
fields on macOS CI. For setting up a real temporary keychain and profiles in CI,
see [iOS signing on a CI machine](ios-signing-ci.md).
