# Coming from `flutter` and `dart` commands

This page maps every stock `flutter` CLI command (`flutter --help`) to its Bazel equivalent in `rules_flutter`, notes the limits of each equivalent, and gives a short block to paste into coding-agent instructions.

For `dart` commands (`dart --help`), see [`rules_dart`'s `docs/cli-parity.md`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_dart/docs/cli-parity.md).

## How the Bazel workflow differs

- **No `flutter build` or `flutter clean`.** `bazel build` and `bazel test` build apps and tests hermetically with content-addressed caching. A build without `-c` is a debug build, unlike `flutter build`: pass `-c opt` for release and `-c opt --@rules_flutter//flutter:profile` for profile. (Android apps use `variant` on `flutter_android_app` instead of `-c`.) [Building an app on purpose](../README.md#building-an-app-on-purpose) says how to keep release apps out of `bazel test //...` and what to build in CI.
- **Checked-in platform pin files (`*_model.json`).** Native build tools do not run inside Bazel build actions. Instead, you run `bazel run //:android_pin` (writes `android_model.json`), `bazel run //:apple_pin` (`apple_model.json` for CocoaPods), or `bazel run //:swiftpm_pin` (`swiftpm_model.json` for SwiftPM) once and commit the result. Re-pin when native plugins or Gradle/Podfile/SwiftPM files change.
- **Bazel reads `pubspec.lock` and never writes it.** Update dependencies with `bazel run @rules_flutter//flutter:pub -- <subcommand>` (or stock `flutter pub get` at the same SDK version when native plugins change before re-pinning), then run `bazel run //:gazelle` if files or imports changed.
- **`flutter_dev` needs a matching stock Flutter installation.** `bazel run @rules_flutter//tools/flutter_dev` builds the binary with Bazel and hands `--use-application-binary` to stock `flutter run` or `flutter attach` for hot reload, hot restart, and `--machine` automation. `rules_flutter` pins SDK artifacts without a runnable `bin/flutter`, so your host `flutter` must match the pinned release in `MODULE.bazel`.

## Command mapping (`flutter --help`)

| Stock `flutter` command | Bazel equivalent | Limits |
| --- | --- | --- |
| `flutter bash-completion` | Not needed | `rules_flutter` does not ship a `bin/flutter` binary; configure shell completion on your host `flutter` if installed. |
| `flutter channel` | Edit `flutter.toolchain(flutter_version = "...")` in `MODULE.bazel` | Supported stable lines (`3.47.9` default, `3.50.4`, `3.44.8`) are pinned by SHA-256 ([`docs/flutter-sdk-versions.md`](flutter-sdk-versions.md)); custom builds use `flutter.version(...)`. |
| `flutter config` | `MODULE.bazel` (`flutter.toolchain(...)`) and `.bazelrc` (`--@rules_flutter//flutter:*`) | Declarative Bazel configuration replaces stateful host tool config. |
| `flutter doctor` | `bazel test //...` (and stock `flutter doctor` for host tools) | Bazel fetches pinned Dart and Flutter artifacts itself; host `flutter doctor` is only needed for `ANDROID_HOME`, Xcode, devices, and the stock `flutter` used by `flutter_dev` or pin commands. |
| `flutter downgrade` | Edit `flutter.toolchain(flutter_version = "...")` in `MODULE.bazel` | Pin an older listed release or custom `flutter.version`; re-run `pub get` and platform pins if needed. |
| `flutter precache` | Not needed | Bazel lazily fetches only the pinned SDK and engine artifacts needed by requested targets. |
| `flutter upgrade` | Edit `flutter.toolchain(flutter_version = "...")` in `MODULE.bazel` | Update the version pin, then update `pubspec.lock` and re-run platform pins if needed. |
| `flutter analyze` | `bazel test //...` (with `dart_analyze` aspect in `.bazelrc`) | Checks `flutter_library`, `flutter_plugin`, `flutter_test`, and `flutter_web_app` (put app code in a `flutter_library` dep of `flutter_application`); generated files (`gen-l10n`, `build_runner`) are staged but not linted; custom analyzer plugins are unsupported. |
| `flutter build` | `bazel build //:<app_target>` (for example `//:app_apk`, `//:app_release_apk`, `//:app_release_bundle`, `//:my_app_ios`, `//:my_app_macos`, `//:my_app_linux`, `//:my_app_windows`, `//:my_app_web`) | Plain `bazel build` builds debug; pass `-c opt` for release and `-c opt --@rules_flutter//flutter:profile` for profile (`variant` controls Android builds). Android/iOS plugins require checked-in `*_model.json` pins; iOS/macOS builds require macOS + Xcode; `--split-debug-info` uses `split_debug_info = True` (Android `//:app_release_symbols`); `--build-name`/`--build-number` map to `--@rules_flutter//flutter:build_name` / `build_number`. |
| `flutter clean` | Not needed | Content-addressed caching invalidates outputs from declared inputs automatically (`bazel clean` is only for troubleshooting). |
| `flutter create` | Stock `flutter create --platforms=... .` | Run stock `flutter create` once when scaffolding a new app or adding a platform directory, then add `MODULE.bazel` and run `bazel run //:gazelle`. |
| `flutter drive` | `bazel test //:drive_test` (`flutter_drive_test`) | Runs a host driver script against a hermetic pinned headless Android emulator (`x86_64` with `/dev/kvm`) or iOS simulator (macOS); desktop/web use `flutter_integration_test`. |
| `flutter gen-l10n` | Automatic in `bazel build` / `bazel test` when `l10n.yaml` sits beside `pubspec.yaml` | `flutter_library`, `flutter_application`, `flutter_web_app`, `flutter_test`, and `flutter_integration_test` generate localizations under `bazel-bin` (`gen_l10n = True` default). Set `gen_l10n = False` if you commit generated files. |
| `flutter pub` | `bazel run @rules_flutter//flutter:pub -- <subcommand>` | Runs the pinned SDK's `dart pub` with `FLUTTER_ROOT` at workspace root (`--directory <subpkg>` for nested packages). Writes `pubspec.lock` and `.dart_tool/package_config.json`, not `.flutter-plugins-dependencies`; when native Android/iOS plugins change, run matching stock `flutter pub get` and re-pin (`//:android_pin`, `//:apple_pin`, `//:swiftpm_pin`). |
| `flutter run` | `bazel run @rules_flutter//tools/flutter_dev -- run --bazel-target=//:app -d <device>` | Builds with Bazel (a debug build, as a plain `bazel build`), writes `.dart_tool/package_config.json`, links generated Dart sources, and runs stock `flutter run --no-pub --use-application-binary`. Needs a matching stock `flutter` on host. For an iPhone or iPad add `--bazel-arg=--ios_multi_cpus=arm64`: without it the build is for the simulator. Pass `--machine` for JSON protocol automation. |
| `flutter test` | `bazel test //...` (`flutter_test`, `flutter_integration_test`) | `flutter_test` runs widget/unit tests hermetically on host; regenerate goldens with `bazel run //:widget_test -- --update-goldens` (`bazel test` rejects `--update-goldens`); collect LCOV via `bazel coverage`; run `integration_test/` via `flutter_integration_test` (`web`, `linux`, `android`, `ios`). |
| `flutter attach` | `bazel run @rules_flutter//tools/flutter_dev -- attach --bazel-target=//:app -d <device>` | Prepares package config and generated links, then forwards `--debug-url` and device flags to stock `flutter attach`; needs a matching stock `flutter` on host. |
| `flutter custom-devices` | Stock `flutter custom-devices ...` | Managed by the host `flutter` installation; pass `-d <id>` to `flutter_dev run`. |
| `flutter devices` | Stock `flutter devices` | Managed by the host `flutter` installation; pass device ids directly to `flutter_dev run -d <id>`. |
| `flutter emulators` | Stock `flutter emulators` | Used for interactive `flutter_dev`; `flutter_integration_test` and `flutter_drive_test` boot their own pinned headless Android emulator or iOS simulator. |
| `flutter install` | `bazel run //:app_install` (Android `flutter_android_app`) | Builds changed split APKs and installs/launches on device in one command; other platforms install via `flutter_dev run` or stock `flutter install`. |
| `flutter logs` | `app.log` events under `flutter_dev run --machine` (or stock `flutter logs`) | Interactive `flutter_dev run` also streams device logs from the stock tool. |
| `flutter screenshot` | `device.takeScreenshot` under `flutter_dev run --machine` (or stock `flutter screenshot`) | Supported on Android and iOS via the stock tool protocol; unsupported for desktop devices. |
| `flutter symbolize` | The decoder `native_stack_traces` 0.7.3: [Decode a stack trace by hand](crash-symbols.md#decode-a-stack-trace-by-hand) | On Flutter 3.44, stock `flutter symbolize -i <stack> -d <symbols>`; from 3.47 on it fails, for stock apps too. Obtain `.symbols` files from `bazel build //:app_release_symbols --output_groups=debug_info` (with `split_debug_info = True` and `obfuscate = True` on `flutter_application`). |
| `flutter widget-preview` | Stock `flutter widget-preview` | Not integrated into Bazel rules; run the host `flutter` tool after populating `.dart_tool/package_config.json`. |

## For coding agents

Paste this block into `AGENTS.md` or `CLAUDE.md`:

```markdown
- Test and analyze with `bazel test //...` (do not run `flutter test` or `flutter build`).
- Check that an app builds in debug, for example `bazel build //:app_linux` (on Android, build the debug `flutter_android_app`). A build with `-c opt` compiles the whole app for release: run one only when a release is asked for.
- Add or update packages with `bazel run @rules_flutter//flutter:pub -- add <pkg>` (or `@rules_dart//dart -- pub add <pkg>` for pure Dart).
- After changing dependencies, Dart files, or imports, run `bazel run //:gazelle` to update `BUILD.bazel` files.
- When native Android or iOS plugins or build files change, run matching stock `flutter pub get` and re-run the pin command: `bazel run //:android_pin`, `bazel run //:apple_pin`, or `bazel run //:swiftpm_pin`.
- Never hand-edit generated files (`*.g.dart`, `bazel-*`, `lib/l10n/`) or checked-in pin files (`android_model.json`, `apple_model.json`, `swiftpm_model.json`).
- Drive a running app in machine mode via `bazel run @rules_flutter//tools/flutter_dev -- run --machine --bazel-target=//:app -d <device>`, send JSON commands (`app.callServiceExtension`, `app.restart`, `app.stop`) on stdin, and wait for `app.started` / read `app.log` on stdout.
```
