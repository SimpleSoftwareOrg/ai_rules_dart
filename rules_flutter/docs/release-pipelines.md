# Release pipelines: Play, TestFlight, fastlane, CI hosts, and attestations

End-to-end delivery from `bazel build` and Bazel signing targets to Google Play, TestFlight, Firebase App Distribution, GitHub Actions (with SLSA build provenance attestations), Codemagic, and Bitrise.

> **Validation status.** The Bazel targets, output paths, and `ANDROID_KEYSTORE_*` variables below match `flutter/private/android_model/tools/Sign.java`, `docs/android-model.md`, and `docs/ios-release.md` (`SignCheck.java` tests `ANDROID_KEYSTORE_*` locally, `e2e/android_modules` runs the Android build, base64 keystore decode, and signing steps in CI in `E2E Linux Android (gradle models 5)`, and `e2e/ios_example` builds an ad-hoc `.xcarchive` on macOS CI). **No live Google Play, TestFlight, Firebase App Distribution, Codemagic, Bitrise, or `actions/attest-build-provenance` run has been executed against real store accounts from this repository**, so every live upload, store, and attestation step below is explicitly marked **"not tested"** (`Part of #562`). Upstream tracking issues: [`#551`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/551) (`dist` target collecting release outputs into one directory) and [`#560`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/560) (headless macOS CI keychain signing).

## Tool to Bazel target and file table

| Tool / step | Input file | Bazel build / run target |
| --- | --- | --- |
| fastlane `upload_to_play_store` / `supply` | `build/app/outputs/bundle/release/app-release.aab` (or `bazel-bin/app_release_bundle.aab` when build-signed) and `bazel-bin/app_release_r8/mapping.txt` (`app_release_desugared_lib_dex/mapping.txt` with core library desugaring) | `bazel run //:app_release_bundle_sign` and `bazel build //:app_release_mapping` |
| fastlane `upload_to_testflight` (`pilot`) | `bazel-bin/my_app_ios_release.ipa` | `bazel build -c opt --ios_multi_cpus=arm64 --apple_generate_dsym //:my_app_ios_release` |
| `xcrun altool` / Transporter / Xcode Organizer | `bazel-bin/my_app_ios_release.ipa` or `bazel-bin/my_app_ios_release.xcarchive` | `bazel build -c opt --ios_multi_cpus=arm64 --apple_generate_dsym //:my_app_ios_release` or `//:my_app_archive` |
| Firebase App Distribution (`firebase appdistribution:distribute`) | `build/app/outputs/flutter-apk/app-release.apk`, `build/app/outputs/bundle/release/app-release.aab`, or `bazel-bin/my_app_ios_release.ipa` | `bazel run //:app_release_sign`, `bazel run //:app_release_bundle_sign`, or `bazel build -c opt --ios_multi_cpus=arm64 //:my_app_ios_release` |
| Firebase Crashlytics | R8 `mapping.txt` and `<application>.android-<arch>.symbols` (Android); `.symbols` and `.xcarchive/dSYMs` (iOS) | `bazel run //:app_release_crashlytics_upload` (Android release with Crashlytics enabled in the pin); `bazel build -c opt --ios_multi_cpus=arm64 --apple_generate_dsym //:my_app_ios_release_symbols //:my_app_archive` (iOS; `split_debug_info = True` for `.symbols`) |
| GitHub `actions/attest-build-provenance` | Signed `build/app/outputs/bundle/release/app-release.aab` or `bazel-bin/my_app_ios_release.ipa` | `bazel run //:app_release_bundle_sign` or `bazel build -c opt --ios_multi_cpus=arm64 --apple_generate_dsym //:my_app_ios_release` |

Once [`#551`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/551) lands, a `dist` target will also copy release artifacts into one stable output directory.

## Android to Google Play (GitHub Actions + fastlane `supply`)

_Status: build, base64 keystore decode, and signing steps **tested** in CI (`E2E Linux Android (gradle models 5)`, `e2e/android_modules`; `SignCheck.java` also checks signing locally); **not tested** against Google Play (the fastlane `supply` upload)._

Never store keystores or passwords in `BUILD.bazel`, `MODULE.bazel`, or `.bazelrc`. In CI:

1. Decode the base64-encoded keystore secret into `$RUNNER_TEMP/upload.jks`.
2. Export `ANDROID_KEYSTORE_FILE`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, and `ANDROID_KEY_PASSWORD` (`Sign.java` reads these environment variables).
3. Run `bazel build //:app_release_mapping` and `bazel run //:app_release_bundle_sign` (writes `build/app/outputs/bundle/release/app-release.aab`).
4. Always delete `$RUNNER_TEMP/upload.jks` (`if: always()`).
5. Upload with fastlane `upload_to_play_store` (`supply`).

<!-- file: snippets/release-pipelines/android.Fastfile -->
```ruby
# android/fastlane/Fastfile — status: not tested
platform :android do
  desc "Upload Bazel-signed AAB and R8 mapping to Google Play internal track"
  lane :deploy_internal do
    upload_to_play_store(
      track: "internal",
      aab: "../build/app/outputs/bundle/release/app-release.aab",
      mapping: "../bazel-bin/app_release_r8/mapping.txt",
      json_key: ENV.fetch("GOOGLE_PLAY_JSON_KEY_PATH"),
    )
  end
end
```

## iOS to TestFlight (fastlane `match` + `upload_to_testflight`)

_Status: **not tested** against Apple Developer / TestFlight (ad-hoc `.xcarchive` packaging tested on macOS CI in `e2e/ios_example`)._

Bazel builds and signs the `.ipa` directly (`flutter_ios_app` + `rules_apple`), so fastlane `gym` / `build_app` is **not** used. See [Releasing an iOS app to TestFlight and the App Store](ios-release.md) (and [`#560`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/560) for headless CI keychain setup):

<!-- file: snippets/release-pipelines/ios.Fastfile -->
```ruby
# ios/fastlane/Fastfile — status: not tested
platform :ios do
  desc "Prepare certificates/profiles before Bazel, then upload Bazel-built IPA"
  lane :fetch_signing do
    app_store_connect_api_key(
      key_id: ENV.fetch("ASC_KEY_ID"),
      issuer_id: ENV.fetch("ASC_ISSUER_ID"),
      key_content: ENV.fetch("ASC_KEY_P8"),
    )
    match(
      type: "appstore",
      readonly: true,
    )
  end

  lane :deploy_testflight do
    app_store_connect_api_key(
      key_id: ENV.fetch("ASC_KEY_ID"),
      issuer_id: ENV.fetch("ASC_ISSUER_ID"),
      key_content: ENV.fetch("ASC_KEY_P8"),
    )
    upload_to_testflight(
      ipa: "../bazel-bin/my_app_ios_release.ipa",
      skip_waiting_for_build_processing: true,
    )
  end
end
```

Run `fastlane fetch_signing` before `bazel build -c opt --ios_multi_cpus=arm64 --apple_generate_dsym //:my_app_ios_release`, then run `fastlane deploy_testflight`.

## Distributing to testers (Firebase App Distribution)

_Status: **not tested** against Firebase App Distribution._

Pass the signed `.apk`, `.aab`, or ad-hoc/development `.ipa` and release token (`FIREBASE_TOKEN` or `GOOGLE_APPLICATION_CREDENTIALS`) via CI environment variables:

<!-- file: snippets/release-pipelines/firebase-app-distribution.sh -->
```sh
# Status: not tested
firebase appdistribution:distribute build/app/outputs/flutter-apk/app-release.apk \
  --app "$FIREBASE_ANDROID_APP_ID" \
  --groups "qa-testers"

firebase appdistribution:distribute bazel-bin/my_app_ios_release.ipa \
  --app "$FIREBASE_IOS_APP_ID" \
  --groups "qa-testers"
```

## Build provenance attestations

_Status: **not tested** in CI._

Generate a SLSA build provenance attestation **after** signing the final `.aab` or `.ipa` using `actions/attest-build-provenance`, and verify downloaded release artifacts with `gh attestation verify`:

<!-- file: snippets/release-pipelines/attest.sh -->
```sh
# Status: not tested
gh attestation verify build/app/outputs/bundle/release/app-release.aab --owner <github-org-or-user>
```

> **Store re-signing note.** Google Play (with Play App Signing) and Apple's App Store re-sign your `.aab`/`.ipa` before delivering binaries to end-user devices, so binaries extracted from a phone have a different digest and signature than the artifact CI uploaded. `gh attestation verify` verifies the **uploaded CI artifact** archived in GitHub Releases or workflow artifacts.

## CI hosts

### GitHub Actions (complete Android release workflow)

_Status: build, base64 keystore decode, and `bazel run //:app_release_bundle_sign` steps **tested** in CI (`E2E Linux Android (gradle models 5)`, `e2e/android_modules`); the Play upload and attestation steps are **not tested** (pinned `bazel-contrib/setup-bazel` SHA matches `.github/workflows/flutter-ci.yaml`)._

Keep `permissions:` minimal—grant `id-token: write` and `attestations: write` only to the release/attestation job—and delete decoded keystores in `if: always()`:

<!-- file: snippets/release-pipelines/release-android.yaml -->
```yaml
# .github/workflows/release-android.yaml — build/sign steps tested in e2e/android_modules; Play upload and attestation not tested
name: Android release
on:
  workflow_dispatch:

permissions: {}

jobs:
  release-android:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write
      attestations: write
    steps:
      - uses: actions/checkout@v4

      - uses: bazel-contrib/setup-bazel@c5acdfb288317d0b5c0bbd7a396a3dc868bb0f86 # 0.19.0
        with:
          bazelisk-cache: true
          repository-cache: true
          disk-cache: true

      - name: Build mapping and unsigned release AAB
        env:
          BUILD_NUMBER: ${{ github.run_number }}
        run: |
          bazel build --@rules_flutter//flutter:build_number="$BUILD_NUMBER" \
            //:app_release_mapping //:app_release_bundle

      - name: Sign release AAB outside Bazel
        env:
          BUILD_NUMBER: ${{ github.run_number }}
          KEYSTORE_B64: ${{ secrets.ANDROID_KEYSTORE_BASE64 }}
          ANDROID_KEYSTORE_PASSWORD: ${{ secrets.ANDROID_KEYSTORE_PASSWORD }}
          ANDROID_KEY_ALIAS: ${{ secrets.ANDROID_KEY_ALIAS }}
          ANDROID_KEY_PASSWORD: ${{ secrets.ANDROID_KEY_PASSWORD }}
        run: |
          set -euo pipefail
          KEYSTORE_PATH="$RUNNER_TEMP/upload.jks"
          printf '%s' "$KEYSTORE_B64" | base64 --decode > "$KEYSTORE_PATH"
          ANDROID_KEYSTORE_FILE="$KEYSTORE_PATH" \
            bazel run --@rules_flutter//flutter:build_number="$BUILD_NUMBER" \
              //:app_release_bundle_sign

      - name: Remove temporary keystore
        if: always()
        run: rm -f "$RUNNER_TEMP/upload.jks"

      - name: Attest signed AAB provenance
        uses: actions/attest-build-provenance@v2
        with:
          subject-path: build/app/outputs/bundle/release/app-release.aab

      - uses: actions/upload-artifact@v4
        with:
          name: android-release
          path: |
            build/app/outputs/bundle/release/app-release.aab
            bazel-bin/app_release_r8/mapping.txt

      - name: Upload to Google Play internal track
        env:
          GOOGLE_PLAY_JSON_KEY_PATH: ${{ runner.temp }}/play-key.json
          PLAY_KEY_JSON: ${{ secrets.GOOGLE_PLAY_SERVICE_ACCOUNT_JSON }}
        run: |
          set -euo pipefail
          printf '%s' "$PLAY_KEY_JSON" > "$GOOGLE_PLAY_JSON_KEY_PATH"
          trap 'rm -f "$GOOGLE_PLAY_JSON_KEY_PATH"' EXIT
          cd android && bundle exec fastlane deploy_internal
```

### Codemagic

_Status: **not tested**._

Install Bazelisk in a pre-build script (macOS M-series instances include Xcode and fastlane), configure and cache your Bazel repository/disk cache (for example `~/.cache/bazel-disk-cache` via `--disk_cache`; on Linux Bazel's default cache is under `~/.cache/bazel`), decode secrets from Codemagic environment groups into `$CM_BUILD_DIR` (cleaned up in a `trap EXIT` block), run `bazel build` and `bazel run //:app_release_bundle_sign`, and hand the output paths (`build/app/outputs/bundle/release/app-release.aab` or `bazel-bin/my_app_ios_release.ipa`) to Codemagic's `publishing:` step or `fastlane`.

### Bitrise

_Status: **not tested**._

Run a **Script** step with `bazel` / `bazelisk` (using Bitrise Generic File Storage / Secret env vars for the keystore or `.p12`, cleaned up via `trap` on exit) to produce `app-release.aab` or `my_app_ios_release.ipa`, then pass those paths as inputs to Bitrise's **Deploy to Bitrise.io**, **Google Play Deploy**, or **Deploy to App Store Connect** steps instead of Gradle/Xcode build steps.

## What does not work

- **`fastlane` `gym` / `build_app`**: Invokes `xcodebuild` against an `.xcodeproj` / `.xcworkspace`. Bazel builds the `.ipa` directly without generating an Xcode project; use `upload_to_testflight(ipa: "...")` directly.
- **Xcode Cloud**: Assumes an Xcode project or workspace and runs Apple's own `xcodebuild` archive pipeline rather than Bazel.
- **Gradle Play Publisher (`com.github.triplet.play`)**: Runs inside Gradle (`./gradlew publishReleaseBundle`) and does not read Bazel's `app-release.aab` output; use `fastlane` `upload_to_play_store` (`supply`) over `build/app/outputs/bundle/release/app-release.aab`.
