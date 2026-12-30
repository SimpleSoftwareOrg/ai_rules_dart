# IDE guide

Set up VS Code, Android Studio / IntelliJ IDEA, Neovim, Zed, and Xcode for a `rules_flutter` workspace. For a pure Dart workspace, see [`rules_dart`'s IDE guide](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_dart/docs/ide.md).

## What works

| Feature | VS Code | Android Studio and IntelliJ |
| --- | --- | --- |
| Completion | Yes, via the Dart and Flutter extensions (`Dart-Code.dart-code`, `Dart-Code.flutter`) after running `flutter_dev ide` for an app target, or `@rules_dart//dart:ide` for pure Dart targets. Library-only Flutter packages without an app target are tracked in [`#505`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/505). | Yes, via the Dart and Flutter plugins after running `flutter_dev ide` and setting the project's Flutter SDK to `.dart_tool/flutter_dev/sdk` ([`#505`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/505) for library-only Flutter packages). |
| Generated files | Yes for generated `.dart` files linked by `flutter_dev ide` or `flutter_dev run` (and `@rules_dart//dart:ide` for pure Dart). When `l10n.yaml` is present, stock `flutter` generates localizations on `flutter_dev run` / `attach`. Standalone `@rules_flutter//flutter:ide` linking is tracked in [`#505`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/505) and automatic rebuild on edit in [`#641`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/641). | Yes, same generated `.dart` links from `flutter_dev ide` / `flutter_dev run` ([`#505`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/505), [`#641`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/641)). |
| Breakpoints | Yes, when launched with the `flutter_dev run <target>` or `flutter_dev attach <target>` configuration in `.vscode/launch.json`. | Yes, when launched with `.run/flutter_dev_<target>.run.xml` using the `.dart_tool/flutter_dev/sdk` shim. |
| Reload on save | Yes, during a `flutter_dev run` or `flutter_dev attach` debug session. | Yes, during a `flutter_dev run` session through the `.dart_tool/flutter_dev/sdk` shim. |
| DevTools | Yes, attached to the active VM Service session started by `flutter_dev run` or `flutter_dev attach`. | Yes, attached to the active VM Service session started through `.dart_tool/flutter_dev/sdk`. |
| Run a test | No, editor test buttons run stock `flutter test` / `dart test` instead of `bazel test`; tracked in [`#588`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/588). Run `bazel test //...` in a terminal. | No, gutter test icons run stock `flutter test` / `dart test` instead of `bazel test` ([`#588`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/588)). Run `bazel test //...` in a terminal. |
| Debug a test | No, gutter test debugging runs stock `flutter test` / `dart test` instead of `bazel test` ([`#588`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/588)). | No, gutter test debugging runs stock `flutter test` / `dart test` instead of `bazel test` ([`#588`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/588)). |

> **Current scope.** These rows describe the behavior implemented in `flutter_dev` and `@rules_dart//dart:ide`. Multi-target `--all`, JSONC merging, and `.vscode/settings.json` generation are implemented in `flutter_dev ide` (live editor verification remains open on [`#508`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/508)). `@rules_flutter//flutter:ide` for library-only Flutter packages ([`#505`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/505)), Bazel-backed test buttons ([`#588`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/588)), and automatic generator rebuilds during `flutter_dev run` ([`#641`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/641)) are still open; manual editor-version verification is tracked on [`#509`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/509).

## Package config and exclusions

1. **Exclude Bazel output symlinks in `analysis_options.yaml`** so the Dart analyzer never walks `bazel-bin`, `bazel-out`, `bazel-testlogs`, or `bazel-<workspace>`:

   ```yaml
   # analysis_options.yaml
   analyzer:
     exclude:
       - "bazel-*/**"
       - "build/**"
   ```

   List every `analysis_options.yaml` (via `dart_analysis_options`) in `dart_analysis_config.options` so editor diagnostics match `bazel test //...` ([side-by-side.md](side-by-side.md#analysis_optionsyaml)).

2. **Write `.dart_tool/package_config.json`, `.dart_tool/package_graph.json`, and generated `.dart` links**:

   ```sh
   bazel run @rules_flutter//tools/flutter_dev -- ide --bazel-target=//:app
   ```

   `flutter_dev ide` requires a stock Flutter installation matching the release pinned in `MODULE.bazel` (see [the `flutter_dev` README](../tools/flutter_dev/README.md)). For pure Dart packages (`dart_library`, `dart_binary`, `dart_test`) without building an app, run `bazel run @rules_dart//dart:ide` (see [`#505`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/505) for extending this to `flutter_library` / `flutter_test` targets).

3. **Bazel extension for `BUILD.bazel` and `.bzl` files**:
   - **VS Code / Cursor**: install **Bazel** (`BazelBuild.vscode-bazel`) for Starlark syntax, formatting, and target navigation.
   - **Android Studio / IntelliJ IDEA**: install the **Starlark** or **Bazel** plugin for `BUILD.bazel` editing; do not let a Bazel sync importer overwrite `.dart_tool/package_config.json`.

## VS Code

1. Run the IDE setup command for your app target (repeat `--bazel-target=<label>` for multiple targets, or pass `--all` to query all host-compatible app targets under the project):

   ```sh
   bazel run @rules_flutter//tools/flutter_dev -- ide --bazel-target=//:app
   ```

   This writes `.dart_tool/package_config.json`, `.dart_tool/package_graph.json`, generated `.dart` symlinks, and a local binary copy at `.dart_tool/flutter_dev/flutter_dev`. For each target, it writes three configurations (`flutter_dev run <label>`, `flutter_dev run <label> (profile)`, and `flutter_dev attach <label>`):

   <!-- block: flutter-dev-vscode-launch -->

   ```json
   {
     "version": "0.2.0",
     "configurations": [
       {
         "name": "flutter_dev run //:app",
         "type": "dart",
         "request": "launch",
         "cwd": "${workspaceFolder}",
         "program": "lib/main.dart",
         "customTool": "${workspaceFolder}/.dart_tool/flutter_dev/flutter_dev",
         "customToolReplacesArgs": 0,
         "toolArgs": [
           "--bazel-target=//:app"
         ]
       },
       {
         "name": "flutter_dev run //:app (profile)",
         "type": "dart",
         "request": "launch",
         "flutterMode": "profile",
         "cwd": "${workspaceFolder}",
         "program": "lib/main.dart",
         "customTool": "${workspaceFolder}/.dart_tool/flutter_dev/flutter_dev",
         "customToolReplacesArgs": 0,
         "toolArgs": [
           "--bazel-target=//:app"
         ]
       },
       {
         "name": "flutter_dev attach //:app",
         "type": "dart",
         "request": "attach",
         "cwd": "${workspaceFolder}",
         "program": "lib/main.dart",
         "customTool": "${workspaceFolder}/.dart_tool/flutter_dev/flutter_dev",
         "customToolReplacesArgs": 0,
         "toolArgs": [
           "--bazel-target=//:app"
         ]
       }
     ]
   }
   ```

   Each entry carries the app's `main` entry as `program`, and the `run` entries include `args: ["--flavor", <flavor>]` when the target has a flavor. If `.vscode/launch.json` already exists, `flutter_dev ide` merges it as JSONC: only entries whose `name` starts with `flutter_dev` are updated or pruned when targets are removed, leaving user configurations, comments, and formatting byte-for-byte intact. If the file cannot be parsed as JSONC, `flutter_dev ide` prints those configurations and exits non-zero.

   For an iPhone or iPad name a `flutter_ios_device_debug_app`: `flutter_dev ide --bazel-target=//:app_iphone`. On a Mac `--all` takes it, too. An app that Bazel cannot analyse, for example an iPhone app without its provisioning profile, `--all` leaves out: it names the app and the reason, and writes the configurations of the others. For the app itself pass the CPU, which the configurations keep: `--bazel-target=//:app_device --bazel-arg=--ios_multi_cpus=arm64`. Without it they build for the simulator.

2. `flutter_dev ide` creates or updates `.vscode/settings.json` non-destructively so VS Code does not overwrite `.dart_tool/package_config.json` on `pubspec.yaml` saves or watch `bazel-*` symlinks:

   <!-- block: flutter-dev-vscode-settings -->

   ```json
   {
     "dart.runPubGetOnPubspecChanges": "never",
     "dart.flutterSdkPath": "<flutter-sdk-root>",
     "files.watcherExclude": {
       "**/bazel-*/**": true
     },
     "search.exclude": {
       "**/bazel-*/**": true
     }
   }
   ```

   Missing keys are added without modifying existing keys, comments, or values; if a key is already set, `flutter_dev ide` leaves it alone and prints the recommended settings. Malformed JSONC causes it to print the recommended settings and exit non-zero. Do not create an empty `WORKSPACE` file just for an editor plugin if it disables the Dart extension's Dart Tooling Daemon (`MODULE.bazel` is sufficient for Bazel 9+).

3. Start debugging from **Run and Debug** with `flutter_dev run //:app`, `flutter_dev run //:app (profile)`, or `flutter_dev attach //:app`. Save Dart files for hot reload, set breakpoints in `lib/`, and open DevTools from the debug toolbar.

## Android Studio and IntelliJ IDEA

1. Run the IDE setup command for your app target:

   ```sh
   bazel run @rules_flutter//tools/flutter_dev -- ide --bazel-target=//:app
   ```

   In addition to `.dart_tool/package_config.json`, `.dart_tool/package_graph.json`, and generated `.dart` symlinks, `flutter_dev ide` writes one `.run/flutter_dev<target>.run.xml` per target (pruning stale `flutter_dev` configs for removed targets) and a shared SDK shim at `.dart_tool/flutter_dev/sdk`:

   <!-- block: flutter-dev-intellij-run -->

   ```xml
   <component name="ProjectRunConfigurationManager">
     <configuration default="false" name="flutter_dev run //:app" type="FlutterRunConfigurationType" factoryName="Flutter">
       <option name="additionalArgs" value="--bazel-target=//:app" />
       <option name="filePath" value="$PROJECT_DIR$/lib/main.dart" />
       <method v="2" />
     </configuration>
   </component>
   ```

2. Open **Settings -> Languages & Frameworks -> Flutter** (macOS: **Settings** / **Preferences**) and set **Flutter SDK path** to `<project>/.dart_tool/flutter_dev/sdk`. Its `bin/flutter` is a copy of `.dart_tool/flutter_dev/flutter_dev` (with a sibling config storing the real SDK root and only shared `--bazel*` flags, while each `.run/` file supplies its own `--bazel-target` and `--flavor` when set) while `bin/dart`, `bin/cache`, `bin/internal`, `packages`, `version`, and `.git` link to your matching stock Flutter SDK.

3. Select `flutter_dev run //:app` from the run configurations menu to build with Bazel, debug with breakpoints, reload on save, and attach DevTools.

## Neovim

Neovim uses `dart language-server --protocol=lsp` (for example with `nvim-lspconfig`'s `dartls` server) and reads only `.dart_tool/package_config.json`, `.dart_tool/package_graph.json`, generated `.dart` symlinks, and a Dart/Flutter SDK matching `MODULE.bazel`. Run `bazel run @rules_flutter//tools/flutter_dev -- ide --bazel-target=//:app` (or `bazel run @rules_dart//dart:ide` for pure Dart targets), exclude `"bazel-*/**"` in `analysis_options.yaml`, and run `flutter_dev run` and `bazel test //...` from a terminal.

## Zed

Zed's built-in Dart support talks directly to `dart language-server` and needs only `.dart_tool/package_config.json`, `.dart_tool/package_graph.json`, generated `.dart` symlinks, and a matching `dart` binary on `PATH`. Run `bazel run @rules_flutter//tools/flutter_dev -- ide --bazel-target=//:app` (or `bazel run @rules_dart//dart:ide` for pure Dart targets), keep `"bazel-*/**"` excluded in `analysis_options.yaml` (and in Zed's `file_scan_exclusions` if desired), and run `flutter_dev run` and `bazel test //...` in Zed's terminal.

## Xcode

Bazel builds iOS and macOS apps directly with `rules_apple` and `rules_swift` and ignores `.xcodeproj` files (`ios/Runner.xcodeproj`, `macos/Runner.xcodeproj`). Use Xcode only to attach the native LLDB debugger to Swift, Objective-C, or C/C++ code (**Debug -> Attach to Process** against an app built with `-c dbg`, or launched via `flutter_dev run --bazel-arg=--compilation_mode=dbg`) or to mint a provisioning profile for physical devices; Dart editing, breakpoints, and hot reload belong in VS Code, Android Studio, Neovim, or Zed via `flutter_dev`.

## Generated code in the dev loop

When generated `.dart` files are linked from Bazel, `flutter_dev` prints the exact generator target labels (`bazel build <generator>`). After editing a generator input, run `ibazel build <generator>` (or `bazel build <generator>`) in a second terminal, then trigger hot reload in the running app; automatic generator rebuilds during `flutter_dev run` are tracked in [`#641`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/641).

## The editor shows red lines

1. **Run the package config command again** (`bazel run @rules_flutter//tools/flutter_dev -- ide --bazel-target=//:app`, or `bazel run @rules_dart//dart:ide` for pure Dart targets) after adding dependencies, changing `BUILD.bazel`, or editing generator definitions. If your editor ran `pub get` on save and overwrote `.dart_tool/package_config.json`, re-run the command and set `"dart.runPubGetOnPubspecChanges": "never"` in VS Code.
2. **Check the SDK path and `bazel-*/**` exclude**: confirm the editor uses a Flutter/Dart SDK matching the version pinned in `MODULE.bazel` (`.dart_tool/flutter_dev/sdk` in IntelliJ/Android Studio) and that `analysis_options.yaml` contains `exclude: ["bazel-*/**"]`.
3. **Restart the analysis server**: in VS Code run **Dart: Restart Analysis Server**; in Android Studio / IntelliJ choose **Restart Dart Analysis Server** in the Dart Analysis tool window (and **Reload All from Disk** if generated symlinks changed).
