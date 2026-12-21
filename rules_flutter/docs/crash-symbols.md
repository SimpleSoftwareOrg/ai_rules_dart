# Crash symbols for Crashlytics and Sentry

Which Bazel symbol and mapping outputs map to Firebase Crashlytics and Sentry, how to upload them safely after `bazel build`, and what changes when `obfuscate` is off.

> **Validation status.** File names, output groups, and Android `<name>_crashlytics_upload` commands below were verified against `flutter/private/apple_symbols.bzl`, `flutter/private/desktop_symbols.bzl`, `flutter/private/flutter_aot_compile.bzl`, `flutter/private/flutter_ios_application.bzl`, `flutter/private/flutter_web_application.bzl`, and `flutter/private/android_model/tools/CrashlyticsUpload.java` (`e2e/android_crashlytics` tests `<name>_crashlytics_upload -- --dry-run` without `firebase` on `PATH`, and execution against a fake `firebase` script via `FIREBASE_CLI`). Live uploads to Firebase Crashlytics and Sentry (`dart run sentry_dart_plugin` / `upload-symbols`) against real or mock servers have **not yet been executed** here and remain tracked on [`#538`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/538), [`#536`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/536) (iOS upload run target), and [`#537`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/537) (combined release symbol zip).

## Symbol files

| File | Made by | Firebase Crashlytics | Sentry |
| --- | --- | --- | --- |
| `<application>.<platform>-<arch>.symbols` (for example `<application>.android-arm64.symbols`, `ios-arm64`, `darwin-arm64`, `linux-x64`, `windows-x64`) | `split_debug_info = True` on `flutter_application` (`debug_info` output group; collected by `<name>_symbols` on Android, iOS, macOS, Linux, and Windows) | `firebase crashlytics:symbols:upload --app=<APP_ID> <folder>` (automated for Android via `bazel run //:<name>_crashlytics_upload`; iOS tracked in [`#536`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/536)) | `dart run sentry_dart_plugin --sentry-define=symbols_path=<dir>` (copy all `.symbols` files into `<dir>`) |
| `<application>.<platform>-<arch>.obfuscation_map.json` | `obfuscate = True` on `flutter_application` (`obfuscation_map` output group; also in `<name>_symbols`) | Not used (Crashlytics uses the `.symbols` DWARF file to deobfuscate Dart stacks) | `dart run sentry_dart_plugin --sentry-define=dart_symbol_map_path=<file>` |
| `mapping.txt` | Android R8 minification (`<name>_mapping` on `flutter_android_app`) | `firebase crashlytics:mappingfile:upload --app=<APP_ID> --resource-file=<values.xml> <mapping.txt>` (automated via `bazel run //:<name>_crashlytics_upload`) | `sentry-cli upload-proguard <mapping.txt>` |
| `.so.sym` / `.so.dbg` in AAB (`BUNDLE-METADATA/com.android.tools.build.debugsymbols/<abi>/`) | `flutter_android_app(..., variant = "release")` when AGP `ndk { debugSymbolLevel }` emits native symbol tables | Consumed by Google Play when you upload the `.aab` (or upload unstripped native `.so` debug files via `firebase crashlytics:symbols:upload`) | `sentry-cli debug-files upload <unstripped_native_dir>` |
| `.dSYM` bundles (`<app>.app.dSYM`, `App.framework.dSYM`, `Flutter.framework.dSYM`, plugin `.dSYM`s) | `--apple_generate_dsym` (`--output_groups=+dsyms` on `flutter_ios_app`, or `xcarchive` `dSYMs/`; `flutter_macos_app` does not currently emit `App.framework.dSYM`, `Flutter.framework.dSYM`, or plugin `.dSYM`s) | Firebase Apple `upload-symbols -gsp GoogleService-Info.plist -p ios <dsym_dir>` (iOS `bazel run` target tracked in [`#536`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/536)) | `sentry-cli debug-files upload --include-sources <dsym_dir>` (or include in `symbols_path` for `sentry_dart_plugin`) |
| Web source maps (`*.dart.js.map` / `*.wasm.map`) | `source_maps = True` on `flutter_web_app` / `flutter_web_bundle` | Not supported (Crashlytics does not ingest Flutter web source maps) | `dart run sentry_dart_plugin --sentry-define=upload_source_maps=true` (or `sentry-cli sourcemaps upload`) |

## Security rules

1. **Never upload inside a Bazel build action.** Build actions must remain offline, deterministic, and secret-free. Always run upload commands via `bazel run` or a post-build CI shell step.
2. **Pass tokens and keys through the environment only.** Supply `SENTRY_AUTH_TOKEN` (for Sentry) and `GOOGLE_APPLICATION_CREDENTIALS` / Firebase CLI credentials (for Crashlytics) from CI secrets or local shell environment variables—never write API tokens or service-account files into `BUILD.bazel`, `MODULE.bazel`, `.bazelrc`, or Bazel action inputs.

## Building the symbols

Configure `split_debug_info = True` (and `obfuscate = True` if obfuscating) on `flutter_application`:

```starlark
# BUILD.bazel
flutter_application(
    name = "my_app",
    main = "lib/main.dart",
    obfuscate = True,
    split_debug_info = True,
    deps = ["@deps//:flutter"],
)
```

Fetch the exact `.symbols` and `.obfuscation_map.json` files shipped by your platform bundle:

```sh
# Android (two separate targets; omitting `+` on --output_groups suppresses default outputs)
bazel build -c opt --output_groups=debug_info,obfuscation_map //:app_release_symbols
bazel build -c opt //:app_release_mapping

# iOS (with Apple .dSYM bundles)
bazel build -c opt --ios_multi_cpus=arm64 --apple_generate_dsym \
  --output_groups=+dsyms //:my_app_ios_release
bazel build -c opt --ios_multi_cpus=arm64 \
  --output_groups=debug_info,obfuscation_map //:my_app_ios_release_symbols

# Linux and Windows (manual target; default outputs include both .symbols and .obfuscation_map.json)
bazel build -c opt //:my_app_linux_symbols
bazel build -c opt //:my_app_windows_symbols
```

## Firebase Crashlytics

### Android (`<name>_crashlytics_upload`)

When your Android pin enables Crashlytics on a release variant, `flutter_android_app` generates `<name>_crashlytics_upload` automatically:

```sh
bazel run //:app_release_crashlytics_upload -- --dry-run
GOOGLE_APPLICATION_CREDENTIALS=/path/to/service-account.json \
  bazel run //:app_release_crashlytics_upload
```

`<name>_crashlytics_upload` reads the Firebase app ID from the pin's `google_app_id` (override with `-- --app <id>`), locates `firebase` via `FIREBASE_CLI` or `PATH`, uploads R8's `mapping.txt` via `firebase crashlytics:mappingfile:upload`, and stages every `.symbols` file from `<name>_symbols` into a temporary directory before running:

```sh
firebase crashlytics:symbols:upload --app=<APP_ID> <symbols_folder>
```

### iOS and manual uploads

Until [`#536`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/536) adds a dedicated iOS upload target, stage your `.symbols` files into a directory for `firebase crashlytics:symbols:upload --app=<APP_ID> <symbols_folder>`, and upload Apple `.dSYM` bundles from your `.xcarchive/dSYMs/` directory with Firebase's Apple `upload-symbols` tool:

```sh
/path/to/upload-symbols -gsp ios/Runner/GoogleService-Info.plist -p ios bazel-bin/my_app_ios_release.xcarchive/dSYMs
```

## Sentry

`sentry_dart_plugin` matches debug files by the build/debug ID embedded inside each symbol file or `.dSYM` rather than by path, and reads `SENTRY_AUTH_TOKEN` from the environment. Run `scripts/upload_sentry_symbols.sh` as a **post-build CI or shell script** (not as a `bazel run` target, because nested `bazel` calls deadlock on the Bazel server lock). Because `//:app_release_symbols` aggregates transition outputs under `bazel-out/<cfg>-ST-<hash>/bin/...` rather than top-level `bazel-bin/`, resolve the emitted file paths with `bazel cquery -c opt --output=files //:app_release_symbols` and stage them into a temporary directory outside the build (**not yet executed against a live or mock Sentry endpoint in this repository**):

<!-- file: snippets/crash-symbols/upload_sentry_symbols.sh -->
```sh
#!/usr/bin/env bash
# scripts/upload_sentry_symbols.sh — post-build CI/shell script (not a `bazel run` target)
set -euo pipefail

: "${SENTRY_AUTH_TOKEN:?Set SENTRY_AUTH_TOKEN in your environment}"
: "${SENTRY_ORG:?Set SENTRY_ORG in your environment}"
: "${SENTRY_PROJECT:?Set SENTRY_PROJECT in your environment}"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

bazel build -c opt --output_groups=debug_info,obfuscation_map //:app_release_symbols
while IFS= read -r path; do
  case "$path" in
    *.symbols) cp "$path" "$STAGE/" ;;
  esac
done < <(bazel cquery -c opt --output=files //:app_release_symbols)

bazel run @rules_dart//dart -- run sentry_dart_plugin \
  --sentry-define="symbols_path=$STAGE" \
  --sentry-define="release=my_app@1.0.0+1"
```

If you wrap the upload in a `bazel run` `sh_binary` instead, pass `data = [":app_release_symbols"]` with `$(rootpaths :app_release_symbols)` and invoke your Sentry CLI directly without calling `bazel` inside the script. When `obfuscate = True`, also pass `--sentry-define="dart_symbol_map_path=<path/to/*.obfuscation_map.json>"` (one obfuscation map per architecture if multiple ABIs exist; filter `*.obfuscation_map.json` from the same `bazel cquery -c opt --output=files //:app_release_symbols` output), and upload R8 `mapping.txt` (`sentry-cli upload-proguard`) or web source maps (`--sentry-define=upload_source_maps=true`) when targeting Android or Web.

## Without `obfuscate`

- Setting `split_debug_info = True` with `obfuscate = False` still extracts DWARF debug tables out of `libapp.so` / `App.framework` into `<application>.<platform>-<arch>.symbols` (`debug_info` output group). Both Firebase Crashlytics and Sentry still use those `.symbols` files to symbolize stripped native/DWARF frames with file names and line numbers.
- No `.obfuscation_map.json` file is emitted (`obfuscation_map` is empty), because Dart library, class, and function names are not obfuscated; omit `--sentry-define=dart_symbol_map_path=...` when `obfuscate = False`.
- Note on Android AABs (`docs/android-model.md`): without `obfuscate`, `libapp.so` is compiled without `--strip` and stripped during packaging (`rdf_native_libs` with `llvm-strip` and `llvm-objcopy`, as AGP does) while keeping `.so.sym` symbol tables; with `obfuscate = True`, `gen_snapshot` strips `libapp.so` directly so `libapp.so.sym` is omitted and the `.symbols` file carries the debug info.
