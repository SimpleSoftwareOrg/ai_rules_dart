# iOS signing on a CI machine

Sign and package release iOS apps (`.ipa` and `.xcarchive`) on a headless macOS CI runner without an interactive Xcode login session. For `.xcarchive` configuration, dSYMs, and uploading to TestFlight or App Store Connect, see [Releasing an iOS app to TestFlight and the App Store](ios-release.md).

> **Validation status.** The keychain and `.p12` import steps below follow Apple's standard `security` workflow for headless macOS runners and have **not yet been executed end-to-end against live Apple Developer credentials in this repository's CI** (tracked in [`#560`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/560) and [`#479`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/479)). In CI today, `e2e/ios_example:app_release_archive` builds an `.xcarchive` on macOS using an ad-hoc signing identity (`--@rules_apple//apple/build_settings:signing_certificate_name=-`) and a placeholder profile; real distribution signing, profile entitlement checks, and extension `TeamIdentifier` verification require a real Apple Developer certificate and provisioning profiles.

## 1. GitHub Actions temporary keychain workflow

On a CI runner, import your `.p12` distribution certificate into a temporary keychain, grant `codesign` partition access so macOS never prompts for a GUI password, run `bazel build`, and delete the temporary keychain even if the build fails (`if: always()`). Keep all passwords and secrets strictly in CI shell steps—never put a password in a `BUILD.bazel` file, `.bazelrc`, Bazel flag, or build action.

```yaml
# .github/workflows/ios-release.yaml (example)
jobs:
  build-ios-release:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v6

      - name: Set up temporary signing keychain
        env:
          BUILD_CERTIFICATE_BASE64: ${{ secrets.APPLE_DIST_CERT_P12_BASE64 }}
          P12_PASSWORD: ${{ secrets.APPLE_DIST_CERT_PASSWORD }}
          KEYCHAIN_PASSWORD: ${{ secrets.MACOS_KEYCHAIN_PASSWORD }}
        run: |
          set -euo pipefail
          KEYCHAIN_PATH="$RUNNER_TEMP/ios-signing.keychain-db"
          CERT_PATH="$RUNNER_TEMP/dist-cert.p12"

          printf '%s' "$BUILD_CERTIFICATE_BASE64" | base64 --decode > "$CERT_PATH"
          security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN_PATH"
          security set-keychain-settings -lut 21600 "$KEYCHAIN_PATH"
          security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN_PATH"

          security import "$CERT_PATH" -P "$P12_PASSWORD" -A -t cert -f pkcs12 \
            -k "$KEYCHAIN_PATH" -T /usr/bin/codesign
          security set-key-partition-list -S apple-tool:,apple:,codesign: \
            -s -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN_PATH"
          security list-keychains -d user -s "$KEYCHAIN_PATH" login.keychain-db

          rm -f "$CERT_PATH"
          security find-identity -v -p codesigning "$KEYCHAIN_PATH"

      - name: Download provisioning profiles before Bazel runs
        env:
          ASC_KEY_ID: ${{ secrets.APP_STORE_CONNECT_KEY_ID }}
          ASC_ISSUER_ID: ${{ secrets.APP_STORE_CONNECT_ISSUER_ID }}
          ASC_KEY_P8: ${{ secrets.APP_STORE_CONNECT_API_KEY }}
        run: |
          set -euo pipefail
          # Download .mobileprovision files into a git-ignored directory (for example //signing)
          # or ~/Library/Developer/Xcode/UserData/Provisioning Profiles/ via fastlane match
          # or an App Store Connect API script before invoking bazel build.
          ./scripts/fetch_ios_profiles.sh

      - name: Build signed release .xcarchive
        run: |
          bazel build -c opt --ios_multi_cpus=arm64 --apple_generate_dsym \
            --@rules_apple//apple/build_settings:signing_certificate_name="Apple Distribution: Example Inc (TEAMID)" \
            //:my_app_archive

      - name: Delete temporary keychain and profiles
        if: always()
        run: |
          security delete-keychain "$RUNNER_TEMP/ios-signing.keychain-db" || true
          security list-keychains -d user -s login.keychain-db || true
          rm -f "$RUNNER_TEMP/dist-cert.p12"
          rm -f signing/*.mobileprovision
          # Also remove profiles installed into ~/Library/Developer/Xcode/UserData/Provisioning Profiles/.
```

- **Always clean up**: `if: always()` ensures `security delete-keychain` runs even when `bazel build` fails or is canceled, leaving no certificate on a self-hosted macOS runner.
- **Other CI systems**: Run the exact same `security create-keychain`, `security import`, `security set-key-partition-list`, `bazel build`, and `trap cleanup EXIT` cleanup commands inside a shell script step.

## 2. Two ways to pass a provisioning profile

`flutter_ios_app` (and `ios_extension`) accepts any `.mobileprovision` file target via `provisioning_profile`:

1. **Direct file label** (recommended in CI when pre-steps write `.mobileprovision` files into a git-ignored folder such as `//signing`):

   ```starlark
   # signing/BUILD.bazel (or exported from a git-ignored folder)
   exports_files(
       [
           "app_store.mobileprovision",
           "development.mobileprovision",
       ],
       visibility = ["//visibility:public"],
   )
   ```

2. **`local_provisioning_profile`** from `@rules_apple//apple:apple.bzl`, which looks up an installed profile by `Name` inside `~/Library/Developer/Xcode/UserData/Provisioning Profiles/`:

   ```starlark
   # signing/BUILD.bazel
   load("@rules_apple//apple:apple.bzl", "local_provisioning_profile")

   local_provisioning_profile(
       name = "app_store",
       profile_name = "My App AppStore",
       tags = ["manual"],
   )
   ```

## 3. Extensions, modes, and flavors

`rules_apple` signs each extension target separately from the app, so the app's `provisioning_profile` is **not** inherited by extensions:

- **One profile per extension**: Pass a dedicated `provisioning_profile` matching that extension's explicit bundle ID and entitlements (such as App Groups) to each `ios_extension`. On iOS device builds, omitting `provisioning_profile` fails analysis; on macOS without a profile (or when signing with `-`), an extension is ad-hoc signed and `codesign --verify --deep --strict` still passes, so verify `TeamIdentifier` across the app and all embedded `.appex` bundles on macOS.
- **Per-mode selection with `select()`**: Use `@rules_flutter//flutter:release` (`-c opt` without `--@rules_flutter//flutter:profile`) to select between release/App Store and development profiles:

  ```starlark
  flutter_ios_app(
      name = "my_app_ios",
      application = ":my_app",
      bundle_id = "com.example.myapp",
      extensions = ["//extensions:widgets"],
      provisioning_profile = select({
          "@rules_flutter//flutter:release": "//signing:app_store.mobileprovision",
          "//conditions:default": "//signing:development.mobileprovision",
      }),
  )
  ```

- **Per-flavor targets**: Give each flavor its own `flutter_application(..., flavor = "...")` and `flutter_ios_app(..., bundle_id = "...", provisioning_profile = "...")` pair so each flavor's bundle ID matches its own App Store and development profiles.

## 4. Choosing the signing identity

Override the signing certificate name on the command line (or in CI `.bazelrc` per workflow) with `rules_apple`'s build setting:

```sh
--@rules_apple//apple/build_settings:signing_certificate_name="Apple Distribution: Example Inc (TEAMID)"
```

For CI structure/dSYM smoke builds without Apple Developer credentials (as `e2e/ios_example:app_release_archive` runs on macOS CI), pass `-` (ad-hoc) with a placeholder profile file so `ProcessAndSign` packs the `.xcarchive` without a Keychain identity; real device installation and App Store Connect validation require a real certificate and profile.

## 5. Integrating `fastlane match`

When your team manages certificates and profiles with `fastlane match`, run `fastlane match` in CI before `bazel build` in read-only mode so it fetches the encrypted certificate into your temporary keychain and downloads `.mobileprovision` files to disk:

1. Point `fastlane match` at the temporary keychain (`MATCH_KEYCHAIN_NAME`, `MATCH_KEYCHAIN_PASSWORD`) and pass your App Store Connect API key (`APP_STORE_CONNECT_API_KEY_*`) and encryption passphrase (`MATCH_PASSWORD`) as CI secrets.
2. Run `fastlane match appstore --readonly`.
3. Either leave the profiles in `~/Library/Developer/Xcode/UserData/Provisioning Profiles/` for `local_provisioning_profile(profile_name = "match AppStore com.example.myapp")`, or copy the downloaded files (`profiles/appstore/AppStore_com.example.myapp.mobileprovision`, and one per extension) into a git-ignored `signing/` directory referenced by `provisioning_profile`.

## 6. Downloading profiles with an App Store Connect API key

Download `.mobileprovision` files in a pre-build shell step (using `fastlane`, an App Store Connect REST API script, or a `bazel run` helper tool executed before `bazel build`)—**never** inside a Starlark repository rule or Bazel build action:

- Repository rules run during dependency loading and should stay reproducible, cached, and free of developer credentials.
- Keeping profile downloads in a separate pre-step outside Bazel's build graph ensures `.p8` API keys stay in CI memory/env and never enter Bazel caches or `.bazelrc` flags.

## 7. Common signing errors

The `rules_flutter`/`rules_apple` messages below match text documented or emitted in this repository; the `errSecInternalComponent` and missing-identity rows describe common macOS/`codesign` failures and have not yet been copied verbatim from a macOS CI run in this repository.

| Error text | Cause | Fix |
| --- | --- | --- |
| `The provisioning_profile attribute must be set for device builds on this platform (ios)` | Building `flutter_ios_app` (or an `ios_extension`) for a physical device without `provisioning_profile`. | Pass `provisioning_profile` on `flutter_ios_app` and on every `ios_extension`. |
| `no provisioning profile was found named …` | `local_provisioning_profile` could not find a `.mobileprovision` with that `Name` in `~/Library/Developer/Xcode/UserData/Provisioning Profiles/`. | Download/install the profile before `bazel build` and inspect names with `security cms -D -i "$f" \| plutil -extract Name raw -`. |
| `Target "//:..." uses entitlements with the "<key>" key, but the profile does not have this key` | Entitlements (such as `aps-environment` or `com.apple.security.application-groups`) are missing from the profile, or a wildcard profile was used. | Use an explicit App ID profile granting that capability for the app and each extension, or pass `entitlements = False` if unused. |
| `errSecInternalComponent` (from `codesign`) | The `.p12` key was imported into the CI keychain without ACL permission for `/usr/bin/codesign`. | Run `security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN_PATH"` after `security import`. |
| No matching signing identity (`no identity found` / keychain item missing) | Temporary keychain is locked, missing from `security list-keychains`, or `--@rules_apple//apple/build_settings:signing_certificate_name` does not match the imported certificate. | Unlock and add the keychain to the user search list (`security list-keychains -d user -s`), check `security find-identity -v -p codesigning "$KEYCHAIN_PATH"`, and match the exact certificate name. |
| `cannot build this app unsigned: rules_apple requires a 'provisioning_profile' for every device build` | `signing = False` was set on a device `flutter_ios_app`. | Remove `signing = False` and set `provisioning_profile` (use `-` for `--@rules_apple//apple/build_settings:signing_certificate_name` with a placeholder profile for CI layout smoke builds). |
