# Releasing a macOS app

Build and sign a macOS Flutter desktop application (`.app`) with `rules_flutter` for direct distribution outside the Mac App Store using a **Developer ID Application** certificate and the **Hardened Runtime**.

> **Validation status.** The `flutter_macos_app` attributes, entitlements wiring, and `codesignopts` pass-through to `rules_apple`'s `macos_application` are verified in `flutter/private/macos_app.bzl`, while macOS CI runtime checks for `flags=...runtime` across all nested `App.framework` / `.dylib` / `.appex` binaries and end-to-end `Developer ID Application` signing with Apple's timestamp service have **not yet been executed on macOS CI or with a live Developer ID certificate** (tracked in [`#540`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/540)).

## Sign with Developer ID

Apple notarization and Gatekeeper require every executable, framework, library, and app extension in a direct-distribution macOS app to be signed with a **Developer ID Application** identity, the **Hardened Runtime** (`--options=runtime`), and a **secure timestamp** (`--timestamp`).

`flutter_macos_app` forwards `codesignopts` directly to `rules_apple`'s `macos_application`:

```starlark
# BUILD.bazel
load("@rules_flutter//flutter:defs.bzl", "flutter_application")
load("@rules_flutter//flutter:macos.bzl", "flutter_macos_app")

flutter_application(
    name = "app",
    main = "lib/main.dart",
    deps = ["@deps//:flutter"],
)

flutter_macos_app(
    name = "app_macos_release",
    application = ":app",
    bundle_id = "com.example.app",
    codesignopts = [
        "--options=runtime",
        "--timestamp",
    ],
)
```

Build the release app (`-c opt`) on macOS (matching the target Mac's CPU architecture) and pass your Developer ID signing identity through `rules_apple`'s build setting:

```sh
bazel build -c opt //:app_macos_release \
  "--@rules_apple//apple/build_settings:signing_certificate_name=Developer ID Application: Example (TEAMID)"
```

### Network requirement and build reproducibility

- **`--timestamp` requires network access** to Apple's timestamp server (`http://timestamp.apple.com/ts01`) at signing time, so offline or sandboxed-no-network signing steps cannot include `--timestamp`.
- **Non-deterministic outputs**: A timestamped signature embeds the signing time, so two release builds produce different signatures and binary bytes even from identical inputs. Keep `--options=runtime` and `--timestamp` on your release target (or behind a release flag / config) rather than your day-to-day debug target.

### Entitlements and JIT in debug vs release

`flutter_macos_app` auto-discovers `macos/Runner/DebugProfile.entitlements` (for `-c dbg` and `--@rules_flutter//flutter:profile`) and `macos/Runner/Release.entitlements` (for default/`fastbuild` and `-c opt` release builds):

- **Release (default / `-c opt`)**: The Flutter template `Release.entitlements` sets `com.apple.security.app-sandbox`. AOT-compiled Dart does **not** require `com.apple.security.cs.allow-jit`. Add any extra permissions your release app needs (such as `com.apple.security.network.client` or `com.apple.security.files.user-selected.read-write`) to `Release.entitlements` or via `additional_entitlements = [...]` (which merges into both debug/profile and release).
- **Debug (`-c dbg`) with Hardened Runtime**: `macos/Runner/DebugProfile.entitlements` includes `com.apple.security.cs.allow-jit` (and `com.apple.security.network.server` for the Dart VM service). Keep `com.apple.security.cs.allow-jit` in debug builds if you test Hardened Runtime with `-c dbg`, because the JIT Dart VM requires writable executable memory; remove or omit it for App Store / notarized release builds unless a dependency genuinely requires it.
- **Unrestricted / non-sandboxed apps**: If distributing outside the Mac App Store without App Sandbox, update `Release.entitlements` accordingly (or pass `entitlements = ...` explicitly—remember omitting `macos/Runner/{DebugProfile,Release}.entitlements` without setting `entitlements` fails at load time).

### App extensions

`rules_apple` signs each `macos_extension` target independently from the host `flutter_macos_app`. Pass `codesignopts = ["--options=runtime", "--timestamp"]` (and matching version, App Sandbox entitlement, and `provisioning_profile` if using App Groups or restricted entitlements) to **every** `macos_extension`:

```starlark
load("@rules_apple//apple:macos.bzl", "macos_extension")

macos_extension(
    name = "widgets",
    bundle_id = "com.example.app.widgets",
    codesignopts = [
        "--options=runtime",
        "--timestamp",
    ],
    entitlements = ":widgets_entitlements.entitlements",
    infoplists = ["widgets/Info.plist"],
    minimum_os_version = "12.0",
    version = ":app_macos_release_version",
    deps = [":widgets_lib"],
)
```

### Keychain setup in CI

On a headless macOS CI runner, import your `Developer ID Application` `.p12` into a temporary keychain (`security create-keychain` / `security unlock-keychain` / `security import ... -T /usr/bin/codesign`), grant `/usr/bin/codesign` partition-list access (`security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN_PATH"`), add it to the user search list (`security list-keychains -d user -s`), run `bazel build`, and delete the temporary keychain in an `if: always()` step (`security delete-keychain`). No provisioning profile is needed for plain Developer ID signing without restricted entitlements (CI keychain setup details are also covered in [`#560`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/560)).

### Verifying the signed bundle locally

Extract `bazel-bin/app_macos_release.zip` with `ditto` (not `unzip`, so signed `.framework` symlinks and extended attributes survive), then inspect the main app and every nested `.framework`, `.dylib`, and `.appex`:

```sh
ditto -x -k bazel-bin/app_macos_release.zip /tmp/app
codesign --verify --deep --strict "/tmp/app/app_macos_release.app"
codesign -dv --verbose=4 "/tmp/app/app_macos_release.app"
find "/tmp/app/app_macos_release.app/Contents" \( -name '*.framework' -o -name '*.dylib' -o -name '*.appex' \) \
  -exec codesign -dv --verbose=4 {} +
```

If you build with `--@rules_apple//apple/build_settings:use_tree_artifacts_outputs=true`, inspect the tree-artifact bundle directly instead: `bazel-bin/app_macos_release.app` when `app_name` is omitted (since `app_name` defaults to the target `name`), or `bazel-bin/<name>_archive-root/<app_name>.app` when `app_name` differs from `name` (run `bazel cquery --@rules_apple//apple/build_settings:use_tree_artifacts_outputs=true --output=files //:app_macos_release` to print the exact path).

Confirm each output reports `flags=...runtime` (Hardened Runtime), a `Timestamp=` entry, and the expected `Authority=Developer ID Application: ...` chain.

### Known limits

- **Single-architecture builds**: `flutter_macos_app` builds for the host Mac's CPU architecture only (`arm64` or `x86_64`), not a universal binary (`#540` / [macOS](../README.md#macos)).
- **Nested binary flags (`App.framework` and plugin `.dylib`s)**: `FlutterMacOS.framework`, `App.framework`, and native plugin `.dylib`s enter `macos_application` via `additional_contents` and `deps` so `rules_apple`'s `ProcessAndSign` signs them during bundling; verifying `flags=...runtime` across every nested binary and running the resulting app under Hardened Runtime on macOS CI remains tracked on [`#540`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/540).
- **Notarization and Mac App Store `.pkg` packaging**: For submitting to Apple's notary service (`notarytool`) and stapling with `flutter_macos_notarize`, see [macOS notarization and DMG distribution](macos-notarization.md). Mac App Store `.pkg` distribution remains tracked in [`#700`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/700).
