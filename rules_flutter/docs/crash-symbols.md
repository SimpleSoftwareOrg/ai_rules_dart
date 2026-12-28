# Crash symbols for Crashlytics and Sentry

Which Bazel symbol and mapping outputs map to Firebase Crashlytics and Sentry, how to upload them safely after `bazel build`, and what changes when `obfuscate` is off.

> **Validation status.** File names, output groups, and the `<name>_crashlytics_upload` / `flutter_symbols_upload` commands below were checked against `flutter/private/apple_symbols.bzl`, `flutter/private/desktop_symbols.bzl`, `flutter/private/flutter_aot_compile.bzl`, `flutter/private/flutter_ios_application.bzl`, `flutter/private/flutter_web_application.bzl`, `flutter/private/flutter_symbols_upload.bzl`, `flutter/private/tools/symbols_upload.dart`, and `flutter/private/android_model/tools/CrashlyticsUpload.java` (`e2e/android_crashlytics` tests `<name>_crashlytics_upload -- --dry-run` without `firebase` on `PATH`, and execution against a fake `firebase` script via `FIREBASE_CLI`; `//flutter/tests:symbols_upload_test` runs the `flutter_symbols_upload` presets against a fake uploader tool). Live uploads to Firebase Crashlytics and Sentry (`dart run sentry_dart_plugin`, `upload-symbols`, `sentry-cli`) against real or mock servers have **not yet been executed** here. Combined release symbol archives use `flutter_symbols_archive` (see [Keep these files for every release](../README.md#keep-these-files-for-every-release)).

## Symbol files

| File | Made by | Firebase Crashlytics | Sentry |
| --- | --- | --- | --- |
| `<application>.<platform>-<arch>.symbols` (for example `<application>.android-arm64.symbols`, `ios-arm64`, `darwin-arm64`, `linux-x64`, `windows-x64`) | `split_debug_info = True` on `flutter_application` (`debug_info` output group; collected by `<name>_symbols` on Android, iOS, macOS, Linux, and Windows) | `firebase crashlytics:symbols:upload --app=<APP_ID> <folder>` (automated for Android via `bazel run //:<name>_crashlytics_upload`; on iOS stage the `.symbols` files for Firebase CLI because `flutter_symbols_upload`'s `crashlytics` preset uploads `.dSYM` bundles only, see [Uploading iOS symbols](ios-release.md#uploading-ios-symbols-flutter_symbols_upload)) | `dart run sentry_dart_plugin --sentry-define=symbols_path=<dir>` (copy all `.symbols` files into `<dir>`), or on iOS `flutter_symbols_upload` with `service = "sentry"` (`sentry-cli debug-files upload`) |
| `<application>.<platform>-<arch>.obfuscation_map.json` | `obfuscate = True` on `flutter_application` (`obfuscation_map` output group; also in `<name>_symbols`) | Not used (Crashlytics uses the `.symbols` DWARF file to deobfuscate Dart stacks) | `dart run sentry_dart_plugin --sentry-define=dart_symbol_map_path=<file>` |
| `mapping.txt` | Android R8 minification (`<name>_mapping` on `flutter_android_app`) | `firebase crashlytics:mappingfile:upload --app=<APP_ID> --resource-file=<values.xml> <mapping.txt>` (automated via `bazel run //:<name>_crashlytics_upload`) | `sentry-cli upload-proguard <mapping.txt>` |
| `.so.sym` / `.so.dbg` in AAB (`BUNDLE-METADATA/com.android.tools.build.debugsymbols/<abi>/`) | `flutter_android_app(..., variant = "release")` when AGP `ndk { debugSymbolLevel }` emits native symbol tables | Read by Google Play when you upload the `.aab` | `sentry-cli debug-files upload <unstripped_native_dir>` |
| `.dSYM` bundles (`<app>.app.dSYM`, `App.framework.dSYM`, `Flutter.framework.dSYM`, plugin `.dSYM`s) | `--apple_generate_dsym` (`--output_groups=+dsyms` on `flutter_ios_app`, or `xcarchive` `dSYMs/`; `flutter_macos_app` does not currently emit `App.framework.dSYM`, `Flutter.framework.dSYM`, or plugin `.dSYM`s) | `flutter_symbols_upload` with `service = "crashlytics"` (`<tool> -gsp <plist> -p ios <dsyms>`, for example `@firebase_ios_sdk//:upload-symbols`); see [Uploading iOS symbols](ios-release.md#uploading-ios-symbols-flutter_symbols_upload) | `flutter_symbols_upload` with `service = "sentry"` (`<tool> debug-files upload <paths>`, for example `@sentry//:sentry-cli`), or `sentry-cli debug-files upload --include-sources <dsym_dir>` (or include in `symbols_path` for `sentry_dart_plugin`) |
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

### iOS (`flutter_symbols_upload`) and manual uploads

Use `flutter_symbols_upload` from `@rules_flutter//flutter:ios.bzl` to create a `bazel run` target that invokes the upload tool outside the build. `service = "crashlytics"` requires `config` (such as `ios/Runner/GoogleService-Info.plist`) and runs `<tool> -gsp <config> -p ios <dsyms>` (for example `@firebase_ios_sdk//:upload-symbols`); it sends the app's `.dSYM` bundles, not Dart `.symbols`. `service = "sentry"` runs `<tool> debug-files upload` with the `.dSYM` bundles, `.symbols` files, and obfuscation maps (for example `@sentry//:sentry-cli`). See [Uploading iOS symbols](ios-release.md#uploading-ios-symbols-flutter_symbols_upload) for the target definitions, including `service = "custom"`, and for the runtime token rules. Preview the command, then run the upload in release mode with dSYM generation enabled:

```sh
bazel run -c opt --ios_multi_cpus=arm64 --apple_generate_dsym //:upload_crashlytics -- --dry-run
bazel run -c opt --ios_multi_cpus=arm64 --apple_generate_dsym //:upload_crashlytics
```

Use the same `bazel run` flags with `//:upload_sentry` (or `//:upload_custom`). For Crashlytics Dart `.symbols` on iOS, stage the `.symbols` files from `<name>_symbols` into a directory and run Firebase CLI:

```sh
firebase crashlytics:symbols:upload --app=<APP_ID> <symbols_folder>
```

For a manual `.dSYM` upload without a target, upload Apple `.dSYM` bundles from your `.xcarchive/dSYMs/` directory with Firebase's Apple `upload-symbols` tool:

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

## Decode a stack trace by hand

Apps built with Flutter 3.47 or later need a newer decoder than the one inside `flutter symbolize`. Up to Flutter 3.50.4 that command ends with "Cannot locate isolate instructions section in snapshot", for stock apps too ([flutter/flutter#191879](https://github.com/flutter/flutter/issues/191879)). The `.symbols` files are right, also those of apps you have already released. Flutter 3.44 is not affected.

Install the decoder once, then give it the `.symbols` file of the same build and the text of the trace, from its first line of stars on:

```sh
bazel run @rules_flutter//dart -- pub global activate native_stack_traces 0.7.3
bazel run @rules_flutter//dart -- pub global run native_stack_traces:decode translate -d app.symbols -i stack.txt
```

A `dart` of your own does the same without `bazel run @rules_flutter//dart --`.

Each platform and CPU type has its own `.symbols` file. When the `build_id` in the trace is not the one of the file, the names are wrong.

## Without `obfuscate`

- Setting `split_debug_info = True` with `obfuscate = False` still extracts DWARF debug tables out of `libapp.so` / `App.framework` into `<application>.<platform>-<arch>.symbols` (`debug_info` output group). Both Firebase Crashlytics and Sentry still use those `.symbols` files to symbolize stripped native/DWARF frames with file names and line numbers.
- No `.obfuscation_map.json` file is emitted (`obfuscation_map` is empty), because Dart library, class, and function names are not obfuscated; omit `--sentry-define=dart_symbol_map_path=...` when `obfuscate = False`.
- Note on Android AABs (`docs/android-model.md`): without `obfuscate`, `libapp.so` is compiled without `--strip` and stripped during packaging (`rdf_native_libs` with `llvm-strip` and `llvm-objcopy`, as AGP does) while keeping `.so.sym` symbol tables; with `obfuscate = True`, `gen_snapshot` strips `libapp.so` directly so `libapp.so.sym` is omitted and the `.symbols` file carries the debug info.
