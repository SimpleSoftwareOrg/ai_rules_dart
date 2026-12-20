# IDE guide

Set up VS Code, Android Studio / IntelliJ IDEA, Neovim, and Zed for a `rules_dart` workspace. For Flutter apps and `flutter_dev ide` launch configurations, see [`rules_flutter`'s IDE guide](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/docs/ide.md).

## What works

| Feature         | VS Code                                                                                                                                                                                    | Android Studio and IntelliJ                                                                                                                                                              |
| --------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Completion      | Yes, via the Dart extension (`Dart-Code.dart-code`) after running `bazel run @rules_dart//dart:ide`.                                                                                       | Yes, via the Dart plugin after running `bazel run @rules_dart//dart:ide` and setting the project's Dart SDK path.                                                                        |
| Generated files | Yes, `bazel run @rules_dart//dart:ide` symlinks generated `.dart` outputs (for example `dart_build_runner`) into the source tree.                                                          | Yes, `bazel run @rules_dart//dart:ide` symlinks generated `.dart` outputs into the source tree.                                                                                          |
| Breakpoints     | Yes for standard Dart launch configurations (`request: "launch"` or attaching to a running VM Service).                                                                                    | Yes for standard Dart run configurations using `.dart_tool/package_config.json`.                                                                                                         |
| DevTools        | Yes, attach to a running VM Service or launch standalone via `bazel run @rules_dart//dart -- devtools`.                                                                                    | Yes, attach to a running VM Service or launch standalone via `bazel run @rules_dart//dart -- devtools`.                                                                                  |
| Run a test      | No, editor test buttons invoke stock `dart test` rather than `bazel test` ([`#588`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/588)). Run `bazel test //...` in a terminal. | No, gutter test icons invoke stock `dart test` rather than `bazel test` ([`#588`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/588)). Run `bazel test //...` in a terminal. |
| Debug a test    | No, gutter test debugging invokes stock `dart test` rather than `bazel test` ([`#588`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/588)).                                    | No, gutter test debugging invokes stock `dart test` rather than `bazel test` ([`#588`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/588)).                                  |

## Package config and exclusions

1. **Exclude Bazel output symlinks in `analysis_options.yaml`** so the Dart analyzer never walks `bazel-bin`, `bazel-out`, `bazel-testlogs`, or `bazel-<workspace>`:

   ```yaml
   # analysis_options.yaml
   analyzer:
     exclude:
       - "bazel-*/**"
   ```

   List every `analysis_options.yaml` (via `dart_analysis_options`) in `dart_analysis_config.options` so editor diagnostics match `bazel test //...` ([Static analysis and formatting](../README.md#static-analysis-and-formatting)).

2. **Generate `.dart_tool/package_config.json`, `.dart_tool/package_graph.json`, and generated `.dart` links** without building kernels or binaries:

   ```sh
   bazel run @rules_dart//dart:ide
   ```

   Pass `--target=//pkgs/my_pkg/...` to scope a subset of targets, or `--check` in CI to fail if configs or links are stale. Add `.dart_tool/` and non-checked-in generated `.dart` paths to `.gitignore`.

3. **Bazel extension for `BUILD.bazel` and `.bzl` files**:
   - **VS Code / Cursor**: install **Bazel** (`BazelBuild.vscode-bazel`).
   - **Android Studio / IntelliJ IDEA**: install the **Starlark** or **Bazel** plugin for `BUILD.bazel` editing; do not let a Bazel sync plugin overwrite `.dart_tool/package_config.json`.

## Editors

- **VS Code**: install **Dart** (`Dart-Code.dart-code`) and **Bazel** (`BazelBuild.vscode-bazel`), run `bazel run @rules_dart//dart:ide`, and add to `.vscode/settings.json`:

  ```json
  {
    "dart.runPubGetOnPubspecChanges": "never",
    "files.watcherExclude": {
      "**/bazel-*/**": true
    },
    "search.exclude": {
      "**/bazel-*/**": true
    }
  }
  ```

  Keep `dart` on `PATH` (or set `"dart.sdkPath"`) matching `dart.toolchain` in `MODULE.bazel`, and do not add an empty `WORKSPACE` file if it disables the Dart extension's Dart Tooling Daemon.

- **Android Studio and IntelliJ IDEA**: install the Dart plugin, run `bazel run @rules_dart//dart:ide`, and set **Settings -> Languages & Frameworks -> Dart -> Dart SDK path** to a Dart SDK matching `dart.toolchain` in `MODULE.bazel`. Run and verify targets with `bazel test //...` and `bazel run //:app` in a terminal.

- **Neovim**: configure `dartls` (`dart language-server --protocol=lsp`), run `bazel run @rules_dart//dart:ide` so `.dart_tool/package_config.json` and generated `.dart` links exist, keep `"bazel-*/**"` excluded in `analysis_options.yaml`, and run `bazel test //...` in a terminal.

- **Zed**: Zed's built-in Dart language server reads `.dart_tool/package_config.json`, `.dart_tool/package_graph.json`, and generated `.dart` links produced by `bazel run @rules_dart//dart:ide`; keep `dart` on `PATH` matching `MODULE.bazel`, keep `"bazel-*/**"` excluded in `analysis_options.yaml`, and run `bazel test //...` in Zed's terminal.

## The editor shows red lines

1. **Re-run `bazel run @rules_dart//dart:ide`** after updating `pubspec.lock`, `BUILD.bazel`, or generator inputs. If your editor ran `dart pub get` on save and overwrote `.dart_tool/package_config.json`, re-run `bazel run @rules_dart//dart:ide` and set `"dart.runPubGetOnPubspecChanges": "never"`.
2. **Check the SDK path and excludes**: confirm the editor's Dart SDK matches `dart.toolchain` in `MODULE.bazel` and `analysis_options.yaml` excludes `"bazel-*/**"`.
3. **Restart the analysis server**: in VS Code run **Dart: Restart Analysis Server**; in Android Studio / IntelliJ choose **Restart Dart Analysis Server** in the Dart Analysis window.
