# Running stock Flutter and Bazel side by side

A project can keep stock `flutter run`, `flutter test`, and `flutter build` working alongside `bazel build` and `bazel test`. If you have not added the Bazel files yet, start with [migrating.md](migrating.md); for a command-by-command mapping and coding-agent notes, see [cli-parity.md](cli-parity.md).

## File ownership

| File or directory | Who writes it | Who reads it | Git | Notes |
|---|---|---|---|---|
| `pubspec.lock` | `flutter pub get` or `bazel run @rules_flutter//flutter:pub -- get` | Both (`flutter.pub` in `MODULE.bazel`) | Commit | Keep both tools on the same Flutter SDK version so the lock does not drift (`README.md`, "Regenerating pubspec.lock"). |
| `.flutter-plugins-dependencies` | `flutter pub get` | Stock `flutter`, `android_pin`, `apple_pin`, `swiftpm_pin` | Ignore | `bazel run @rules_flutter//flutter:pub -- get` does not write it; Bazel builds generate registrants from the build graph. |
| `android_model.json` / `apple_model.json` / `swiftpm_model.json` | `bazel run //:android_pin`, `//:apple_pin`, `//:swiftpm_pin` | Bazel (`android_model`, `apple_model`, `flutter.pub`) | Commit | Run `flutter pub get` before pinning; verify freshness in CI with `--check`. Stock `flutter` ignores them. |
| `linux/flutter/generated_plugin_registrant.{cc,h}`, `windows/flutter/generated_plugin_registrant.{cc,h}` | `flutter pub get` / `flutter build` | Stock CMake builds | Keep stock's | Bazel generates its own registrant in `bazel-bin` from `FlutterInfo` and does not read or overwrite the in-tree copy (with `generated_registrant = False` it compiles the in-tree copy and checks it). |
| `.dart_tool/package_config.json` | `flutter pub get`, `@rules_flutter//flutter:pub`, or `flutter_dev` | Stock `flutter`, `dart analyze`, IDEs | Ignore | Bazel builds generate their own hermetic `package_config.json` in `bazel-bin`. |
| `*.g.dart` | `dart run build_runner` or Bazel `dart_build_runner` | Both | Pick one | Either commit them for stock without declaring `dart_build_runner` for the same outputs, or generate with Bazel, exclude from `BUILD.bazel` `glob`s, and let `flutter_dev` symlink them (`.gitignore` them). |
| `lib/l10n/app_localizations*.dart` | Stock `flutter gen-l10n` or Bazel `gen_l10n` | Both | Usually ignore | With `l10n.yaml`, Bazel writes these in `bazel-bin` and drops in-tree copies from plain-list `srcs`; ignore them so stock `flutter gen-l10n` leaves `git status` clean, or commit them and set `gen_l10n = False`. |
| `build/` & `bazel-*` | `flutter` (`build/`), `bazel` (`bazel-bin`, `bazel-out`, `bazel-testlogs`, `bazel-<workspace>`) | Each tool's own outputs | Ignore both | Exclude both in `analysis_options.yaml` so `dart analyze` and IDE servers never walk Bazel symlink trees. |

## `.gitignore`

Paste these entries into your project's `.gitignore` so neither `flutter` nor `bazel` dirties `git status`:

```gitignore
# Bazel outputs and user overrides
/bazel-*
.bazelrc.user

# Stock Flutter build outputs and tool state
/build/
# Covers .dart_tool/package_config.json, package_graph.json, flutter_dev/, flutter_build/
.dart_tool/
.flutter-plugins-dependencies

# Generated l10n files when Bazel owns gen-l10n (also prevents flutter_dev links from showing as dirty)
/lib/l10n/app_localizations*.dart

# Optional: IDE files written by `flutter_dev ide`
/.vscode/
/.run/
```

If Bazel owns `dart_build_runner` outputs and `flutter_dev` symlinks them into the source tree, ignore those `*.g.dart` paths too.

## `analysis_options.yaml`

Exclude Bazel's output symlinks and `build/` from the Dart analyzer so `flutter analyze`, `dart analyze`, and Bazel's `dart_analyze` aspect analyze only your sources:

```yaml
analyzer:
  exclude:
    - "bazel-*/**"
    - "build/**"
```

Note that Bazel's `dart_analyze` aspect does not run analyzer plugins (`riverpod_lint`, `bloc_lint`, `custom_lint`), so keep `dart analyze` or `flutter analyze` in CI if your project uses them.

Keep IDE analysis and Bazel `dart_analyze` in sync: your IDE walks up from each Dart file to the nearest `analysis_options.yaml` on disk, whereas Bazel stages only the `analysis_options.yaml` files declared via `dart_analysis_options` in your root `dart_analysis_config`. List every `analysis_options.yaml` in the repository in `dart_analysis_config.options` (with any `include: package:...` ruleset packages in each `dart_analysis_options`'s `deps`); if you generate `BUILD.bazel` files with Gazelle, running `gazelle -mode=diff` in CI catches any `analysis_options.yaml` missing from `BUILD.bazel` before IDE and Bazel diagnostics drift.

## Running `flutter run` and `flutter test` beside `bazel build` and `bazel test`

- **Match the Flutter SDK version.** Pin `flutter.toolchain(flutter_version = "...")` in `MODULE.bazel` to the same Flutter release installed on developer machines. After editing `pubspec.yaml`, run `bazel run @rules_flutter//flutter:pub -- get` (or `flutter pub get` with that exact SDK version) and re-run any platform pin (`//:android_pin`, `//:apple_pin`, `//:swiftpm_pin`) if native plugins changed.
- **Keep stock `flutter test` and `flutter run` working.** Because Bazel adds only `MODULE.bazel`, `MODULE.bazel.lock`, `BUILD.bazel`, `.bazelversion`, `.bazelrc`, and optional `*_model.json` pins, `flutter test`, `flutter analyze`, `flutter run`, and `flutter build` continue to read your unmodified `pubspec.yaml`, `lib/`, `test/`, and platform folders.
- **Avoid unnecessary pub rewrites.** When running stock `flutter` after Bazel or `flutter_dev` has populated `.dart_tool/package_config.json`, `flutter test --no-pub` and `flutter run --no-pub` skip re-running `pub get`.
- **Use `flutter_dev` for Bazel-built hot reload.** `bazel run @rules_flutter//tools/flutter_dev -- run --bazel-target=//:app -d <device>` builds the binary with Bazel, writes `.dart_tool/package_config.json` and `.dart_tool/package_graph.json`, links generated Dart sources, and hands off to stock `flutter run --no-pub --use-application-binary`. `flutter_dev ide --bazel-target=//:app` sets up VS Code and IntelliJ/Android Studio launch configs; see [tools/flutter_dev/README.md](../tools/flutter_dev/README.md).
- **Localizations with `flutter_dev`.** When `l10n.yaml` is present, stock `flutter run` / `flutter_dev run` runs `gen-l10n` into `lib/l10n/` while Bazel builds read its own `bazel-bin` outputs and ignore the in-tree generated copy; keeping `/lib/l10n/app_localizations*.dart` in `.gitignore` keeps `git status` clean after both.
