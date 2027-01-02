# API stability: what 1.x promises

What `ai_rules_dart` (`@rules_dart`) and `ai_rules_flutter` (`@rules_flutter`) promise about their API from 1.0.0 on:
which files, names, attributes and flags are public, how a name goes away, and which parts may still change. Read it
before you depend on a name or plan an upgrade. Versions of Flutter, Dart, Bazel and Xcode are a separate page:
[SUPPORT.md](SUPPORT.md).

## What is public

The public API is every name in [public-api.md](public-api.md). That list is made from the code by
[`public_api_test.py`](public_api_test.py), and a pull request that adds, removes or renames a public name fails
that test until the list says the same. The rule it applies:

- **Files**: a `.bzl` file you can `load()` (its load visibility is public) that is not in a folder named `private`,
  `internal`, `tests` or `e2e`, nor in a module's `docs`, `tools` (but for `tools/apple_pin`, `tools/doctor`,
  `tools/flutter_dev`, `tools/swiftpm_pin` and `tools/update_goldens` of `rules_flutter`, which users run) or
  other development folders.
- **Names**: what such a file exports (rules, macros, providers, module extensions and their tags, functions,
  constants), with their attributes, parameters and fields. Names that start with `_` are never public.
- **Targets**: every target with `//visibility:public` in a public package: flags and settings, toolchain types,
  runnable targets (`bazel run @rules_dart//dart`, `bazel run @rules_dart//dart:ide`,
  `bazel run @rules_flutter//flutter:flutter`, `bazel run @rules_flutter//flutter:ide`, `bazel run @rules_flutter//flutter:pub`,
  `bazel run @rules_flutter//tools/doctor`, `bazel run @rules_flutter//tools/flutter_dev`,
  `bazel run @rules_flutter//tools/update_goldens`, `bazel run @rules_dart//dart/pub/plan`), `bzl_library` targets
  and exported files.
- **Build features**: the features a rule reads, which you turn on or off with `--features` or
  `package(features = ...)`, such as `dart_layering_check`, `dart_hook_minimum_os_check`, `analyze_size`,
  `flutter_registrant_check` and `low_memory_tests`.
- **Gazelle**: the directives of the Dart Gazelle plugin, and the plugin's label `@rules_dart//gazelle/dart`, which
  stays in `rules_dart` for all of 1.x (`rules_dart/docs/adr/0007-gazelle-plugin-in-the-core-module.md`).
- **Made when a repository is fetched**, so not in the list but public all the same: the macros of a pin's repository
  (`flutter_android_app`, `flutter_android_apk_test`, `flutter_android_bundle_test` and `flutter_android_sign_test` in
  `@android_model//:defs.bzl`; `flutter_ios_app` in `@apple_model//:defs.bzl`), the targets the pub hubs make for each
  package, and the targets a documented macro makes beside the one you name (`<name>_symbols`, `<name>_mapping` and
  `<name>_crashlytics_id` of `flutter_android_app`; `<name>_symbols` and `<name>_version` of `flutter_ios_app` and
  `flutter_macos_app`; `<name>_symbols` of `flutter_linux_app` and `flutter_windows_app`).
- **Output groups** named in a module's README:

  | Module | Output group | On |
  |---|---|---|
  | `rules_dart` | `snapshot`, `debug_info` | `dart_binary` |
  | `rules_dart` | `dart_analyze`, `dart_format` | every target the `dart_analyze` aspect visits |
  | `rules_dart` | `dart_fix_manifest`, `dart_fix_fixes` | `dart_fix` targets only, not the aspect on other targets (#822) |
  | `rules_dart` | `dart_ide_packages`, `dart_ide_generated` | every target the `dart_ide_files` aspect visits |
  | `rules_flutter` | `obfuscation_map`, `debug_info`, `version` | `flutter_application` |
  | `rules_flutter` | `debug_info`, `obfuscation_map` | `flutter_linux_app` |
  | `rules_flutter` | `debug_info`, `obfuscation_map` | `flutter_linux_bundle` |
  | `rules_flutter` | `debug_info`, `obfuscation_map` | `flutter_windows_app` |
  | `rules_flutter` | `debug_info`, `obfuscation_map` | `flutter_windows_bundle` |
  | `rules_flutter` | `flutter_assets` | `flutter_ios_framework` with `split_debug_assets` |
  | `rules_flutter` | `hdrs`, `srcs` | `flutter_ios_registrant_gen` |
  | `rules_flutter` | `engine_maven` | `flutter_android_aar` |
  | `rules_flutter` | `test_kernel`, `test_assets` | `flutter_test` (`test_kernel` is always a whole program, linked without any shared part) |

- **Pin files**: `android_model.json`, `apple_model.json` and `swiftpm_model.json` (see below).
- **Tags**: `no-dart-analyze` and `no-dart-format` on Dart targets (skip analysis or format checking under `dart_analyze` and `dart_analysis_test`).

The files per module, today (public-api.md has every name in them):

| Module | Files to load | Module extensions |
|---|---|---|
| `rules_dart` | `@rules_dart//dart:analyze.bzl`, `@rules_dart//dart:defs.bzl`, `@rules_dart//dart:extensions.bzl`, `@rules_dart//dart:ide.bzl`, `@rules_dart//dart:providers.bzl`, `@rules_dart//dart:repositories.bzl`, `@rules_dart//dart:toolchain.bzl`, `@rules_dart//dart:utils.bzl`, `@rules_dart//dart/pub:defs.bzl`, `@rules_dart//dart/pub:extensions.bzl`, `@rules_dart//dart/pub/plan:defs.bzl` | `dart`, `pub` |
| `rules_flutter` | `@rules_flutter//flutter:android.bzl`, `@rules_flutter//flutter:defs.bzl`, `@rules_flutter//flutter:extensions.bzl`, `@rules_flutter//flutter:ide.bzl`, `@rules_flutter//flutter:ios.bzl`, `@rules_flutter//flutter:linux.bzl`, `@rules_flutter//flutter:macos.bzl`, `@rules_flutter//flutter:native_assets.bzl`, `@rules_flutter//flutter:providers.bzl`, `@rules_flutter//flutter:toolchain.bzl`, `@rules_flutter//flutter:utils.bzl`, `@rules_flutter//flutter:web.bzl`, `@rules_flutter//flutter:windows.bzl` | `flutter`, `android_model`, `apple_model` |

The test checks that this table names exactly the public files and module extensions.

### Not promised

- Anything in a `private` or `internal` folder, and every name, attribute, field or build feature that starts with `_`.
- Action mnemonics (`DartAnalyze`, `DartAnalyzeBig`, `DartAnalyzerSummary`, `DartAnalyzerSummaryBig`, `DartAnalyzerSdkSummary`, `DartFormat`, `DartFormatOptions`, `DartFix`, `DartBaselineValidate`, `DartBaselineSlice`, `DartKernel`, `DartKernelBig`, `DartKernelLink`), `--worker_extra_flag` worker options (`--analysis-*`, `--verify-analysis-cache`, `--worker-timing`, etc.) and progress messages, internal output groups not listed above (`dart_analyzer_summaries`, `dart_format_config`), internal providers (`DartAnalysisModeInfo`, `DartFixOutputsInfo`, `DartAnalysisConfigInfo`, `DartAnalyzerSummaryInfo`), the names and layout of files that are in no output group and no provider field, and the bytes of any output (a new Flutter or Dart release changes them anyway).
- Custom lints and analyzer plugins (`plugins:` in `analysis_options.yaml`) are unsupported; `//dart/lints:rules_dart_project_lints` is private to `rules_dart`.
- The text of messages and errors, beyond what [Messages](#messages) says.
- The e2e workspaces, the tests and the development tools of the modules.

## Versions: SemVer from 1.0.0

From 1.0.0, each module follows [Semantic Versioning](https://semver.org/):

- **Major** (2.0.0): may remove or change public API, after the deprecation below.
- **Minor** (1.x.0): new API, new deprecations, changes to experimental and beta parts, and new checks that start as
  warnings (see [Wrong results](#wrong-results)).
- **Patch** (1.x.y): fixes only. No public name, attribute, default or flag changes.

A new default of public API is a breaking change. A minor release may still change a default that changes no result, and
three defaults that do, each named below: the meaning of a build without `-c`, whether a `flutter_test` tracks widget
creation, and whether a pubspec-less `flutter_test` bundles every regular dependency of its hub.

### Defaults that change no result

A minor release may change the default of a flag that decides only speed, memory and disk use, never the result of a
build or a test, when:

1. the old value stays available in all of 1.x,
2. the release notes name the new default and the way back,
3. the table below lists the change. `docs/api_release_check.py` has the same list and accepts nothing else.

| Date | Flag | Old default | New default | Why |
| --- | --- | --- | --- | --- |
| 2026-12-24 | `@rules_flutter//flutter:test_snapshot_kind` | `"core"` | `"auto"` | Widget tests start faster and take more memory; the same passes, failures, golden pixels and coverage |

The table may name a change before a release has it. A difference in results found later is a bug of the new default and
turns it back.

To go back, set the old value, for example `build --@rules_flutter//flutter:test_snapshot_kind=core` in `.bazelrc`.

On macOS `test_snapshot_kind` is always `"core"` again from rules_flutter 1.9.1 on: with 1.9.0, tests crashed at startup
on some Macs.

`flutter_dev run` follows the same rule with its compile server: in a debug session it is the rules' own reload compiler
where the Dart version has one, and was that of the stock `flutter` tool before. It decides only how much a hot reload
compiles. `--bazel-reload-compiler=stock` is the way back, for all of 1.x. A hot reload that shows something else than
with the stock one is a bug of the new default.

### A build without `-c` (rules_flutter 1.15.0)

Before 1.15.0 `bazel build` without `-c` made a release build of a Flutter app; from 1.15.0 on it makes a debug build.
This changes a result, so by the rule above it belongs in 2.0.0. It is an exception, decided for this default alone: hardly anybody expects a release from a plain build, one setting in `.bazelrc` brings the old meaning back for all
of 1.x (`common --@rules_flutter//flutter:fastbuild_mode=release`), and the commands of the rules that ship an app refuse
a debug build that nobody asked for. `-c dbg`, `-c opt` and the `variant` of an Android app keep their meaning.

### Tests track widget creation (rules_flutter 1.16.0)

From 1.16.0 on a `flutter_test` that sets no `track_widget_creation` tracks widget creation; before, it did not. This can
change what a test sees, so by the rule above it belongs in 2.0.0. It is the second exception, decided for this default
alone:

- **What changes:** two equal `const` widgets written at different places are no longer `identical`, and the error texts
  of a widget name where it was created. A test that relies on one of the two can fail.
- **Why now:** stock `flutter test` does the same, and tests and a debug build of the app then compile each module once
  instead of twice.
- **The way back**, for all of 1.x: `common --no@rules_flutter//flutter:test_track_widget_creation` in `.bazelrc`, or
  `track_widget_creation = False` on one test. A test that says `True` or `False` is not affected.

`docs/api_release_check.py` accepts this new default of the flag and no other value of it.

### Pubspec-less tests bundle only their dependencies (rules_flutter 1.18.0)

From 1.18.0 on a `flutter_test` without a `pubspec` or an explicit `pub_packages` bundles only the packages its `deps`
reach (plus `sky_engine` in the package config for `NOTICES`), instead of every regular dependency of its hub
(`@<hub>//packages:main`). This can change what a test sees, so by the rule above it belongs in 2.0.0. It is the third
exception, decided by the owner for this default alone:

- **What changes:** a pubspec-less `flutter_test` that loads an asset, font, shader, or licence from a hub package
  outside its `deps` fails with `Unable to load asset: "packages/<pkg>/<path>".` (or, for an undeclared font package,
  draws fallback glyphs in a golden). Adding an unrelated package to `pubspec.lock` no longer enters the bundle or
  invalidates it.
- **Why now:** every pubspec-less test paid in its own `FlutterAssets` action to bundle unrelated hub packages (often
  hundreds of locale files, fonts, or shaders) and reran when an unrelated package was added to the lock.
- **The way back**, for all of 1.x: `test --@rules_flutter//flutter:test_bundle_hub_packages=true` in `.bazelrc`,
  `pub_packages = "@<hub>//packages:main"` on one test, or `pubspec = "pubspec.yaml"` (with `pubspec_srcs` for its
  assets, and `pub_packages = "@<hub>//packages"` for dev-only licences in `NOTICES.Z`). Tests with a `pubspec` or
  explicit plain `pub_packages` and all apps are not affected.

### Breaking changes

A breaking change needs a major release, with an entry in the upgrade steps ([upgrading.md](upgrading.md)) and a `!`
commit. The two modules are versioned apart; each release of `rules_flutter` names the lowest `rules_dart` it needs.

## Pin files

`android_model.json`, `apple_model.json` and `swiftpm_model.json` are public. A pin file written by 1.0.0 loads in
every 1.x release: new data goes into new optional keys that an older file does not have, and the schema number of a
pin file goes up only in a major release. A newer release that needs data an old pin file lacks fails with the command
that writes the pin again, never with a wrong build. The names and shapes of the extension tags that read them are
settled (#437).

## Deprecation

A public name, attribute, field, flag or directive goes away like this:

1. A minor release marks it deprecated: its doc text starts with "Deprecated." and names the replacement, and using it
   prints one message (per target or per module extension use) that names the new name and the release that removes
   it.
2. It keeps working for at least **2 minor releases and 90 days**, whichever is longer.
3. It goes away only in a major release, listed in the release notes and the upgrade steps.

While one platform has no replacement yet, only the docs say "Deprecated." and nothing is printed, so that a build
with no way out is not noisy. Example: the `swift_package_*` readers of `flutter.pub`, which are the only pinned
SwiftPM way on macOS until #485.

Deprecated in 1.0.0, removed in 2.0.0:

| Module | Name | Replacement |
|---|---|---|
| `rules_flutter` | `FlutterSdkInfo.dart` | `resolve_exec_dart(ctx)` with `@rules_dart//dart:exec_tools_toolchain_type` |
| `rules_flutter` | `FlutterSdkInfo.tool_files` | the action-specific `dart_vm_files`, `dart_pub_files`, `dart2wasm_files`, `dart2js_files` |
| `rules_flutter` | `FlutterApplicationInfo.is_debug` | `mode` |
| `rules_flutter` | `flutter.pub(swift_package_resolved, swift_package_sha256, swift_package_build_files)` | `swiftpm_model` (iOS now, macOS with #485); docs only, no message (#756, #758) |
| `rules_flutter` | `flutter_native_library(binding_contract)` and `FlutterNativeLibraryInfo.binding_contract` | none: nothing reads it since #918 (#921) |
| `rules_flutter` | `flutter_application(min_os_version)`, `flutter_aot_target(min_os_version)` | `minimum_os_version` (#438) |
| `rules_flutter` | `flutter_android_aar(package_name)`, `flutter_drive_test(package_name)` | `android_package` (#438) |
| `rules_flutter` | `ios_sim_debug_app` | `flutter_ios_simulator_debug_app` (#438) |
| `rules_flutter` | `flutter.pub(ios_plugin_deps, ios_plugin_defines)` | `apple_plugin_deps`, `apple_plugin_defines` (#437) |

## Native packages of Apple plugins

As decided in #756 (owner decision of 2026-12-15):

| Way | In 1.x |
|---|---|
| `apple_model.pin` (CocoaPods, `flutter_apple_pin`, `apple_model.json`) | stable on iOS, fully supported for all of 1.x, new features included |
| `swiftpm_model` (`bazel run //:swiftpm_pin`, `swiftpm_model.json`) | stable on iOS and supported |
| both models on one hub (`swiftpm_model` of `apple_model.pin`) | stable on iOS and supported for all of 1.x; `rules_flutter/e2e/ios_mixed` proves it (see [SUPPORT.md](SUPPORT.md)) |
| `swift_package_resolved`, `swift_package_sha256`, `swift_package_build_files` | deprecated in the docs, no message; removed in 2.0.0 (#758) |
| `ios_podfile_lock`, `ios_pod_deps`, `ios_pod_ignore` | removed in 1.0.0 (#920) |
| `swift_package_product_deps`, `apple_plugin_deps`, `apple_plugin_defines` | stable (`ios_plugin_deps`, `ios_plugin_defines` deprecated in 1.0.0, removed in 2.0.0; #437) |

Neither model is recommended over the other: an app picks by whether SwiftPM is on in its pubspec, and an app with
both uses both. `apple_model` is iOS only (macOS hybrid is unsupported; see
[CocoaPods model limits](../rules_flutter/docs/ios-pods-from-model.md#limits)).

## Static analysis and linting

Classification of the `rules_dart` analysis, formatting, and lint surface (#1151):

| Surface | Item | In 1.x |
|---|---|---|
| Rules (`@rules_dart//dart:defs.bzl`) | `dart_analysis_options` (`src`, `deps`), `dart_analysis_config` (`options`, `baseline`, `ignore_plugins`, `fatal_plugins`, `fatal_infos`, `fatal_warnings`), `dart_analysis_test` (`targets`), `dart_fix` (`target`), `dart_format` | stable |
| Aspect (`@rules_dart//dart:analyze.bzl`) | `dart_analyze` | stable |
| Config flags (`@rules_dart//dart:BUILD.bazel`) | `@rules_dart//dart:analysis_config`, `@rules_dart//dart:fix_codes` | stable |
| Provider (`@rules_dart//dart:providers.bzl`) | `DartAnalysisOptionsInfo` (`file`, `packages`, `transitive_srcs`, `transitive_resources`) | stable |
| Output groups | `dart_analyze`, `dart_format` (visited targets); `dart_fix_manifest`, `dart_fix_fixes` (`dart_fix` targets only) | stable |
| Tags | `no-dart-analyze`, `no-dart-format` | stable |
| Performance & worker flags (`@rules_dart//dart:BUILD.bazel`) | `@rules_dart//dart:analyzer_summaries`, `@rules_dart//dart:analyzer_split_summaries`, `@rules_dart//dart:analyzer_summary_tool` | experimental: may change or go away in any minor release |
| Mnemonics & `--worker_extra_flag` options | `DartAnalyze`, `DartAnalyzeBig`, `DartAnalyzerSummary`, `DartAnalyzerSummaryBig`, `DartAnalyzerSdkSummary`, `DartFormat`, `DartFormatOptions`, `DartFix`, `DartBaselineValidate`, `DartBaselineSlice`, `DartKernel`, `DartKernelBig`, `DartKernelLink`, and `--worker_extra_flag` worker options in `rules_dart/README.md` | experimental / not promised: upcoming optimization issues will change them |
| Internal output groups & providers | `dart_analyzer_summaries`, `dart_format_config`, `DartAnalysisModeInfo`, `DartFixOutputsInfo`, `DartAnalysisConfigInfo`, `DartAnalyzerSummaryInfo` | not promised (internal) |
| Custom lints & project lint library | Custom lints (e.g. `custom_lint`, analyzer `plugins:`) and `//dart/lints:rules_dart_project_lints` | custom lints unsupported; `rules_dart_project_lints` is private to `rules_dart` |

## Experimental and beta

- **Experimental**: the doc text starts with "Experimental." (a flag: its comment). It may change or go away in a
  minor release, with a release note and no deprecation period. Never in a patch release.
- **Beta**: a whole platform or kind of app. Its API follows the same rule as experimental, and its builds may print
  a notice. Each item says what is missing to become stable.

Experimental in 1.0.0 (public-api.md marks those that are Starlark names):

| Item | Where | Stable when |
|---|---|---|
| `closed_outlines` | `@rules_dart//dart:closed_outlines` | not planned: its outputs grow a lot on deep graphs |
| `shared_test_part` | `@rules_dart//dart:shared_test_part` | kept off by default for older `rules_flutter` releases; replaced by `@rules_dart//dart:dart_test_part` and `@rules_flutter//flutter:flutter_test_part` (both stable and on by default) |
| `dart_link_hook` and `link_hook_assets` | `@rules_dart//dart:defs.bzl`, `flutter_application` | recorded uses and link hooks are stable in the Dart SDK |
| `owned` and `edges` of `DartKernelInfo` | `@rules_dart//dart:providers.bzl` | #765 settles their shape |
| `dart_module_compiler_sources` and `module_compiler_sources` of `dart_register_toolchains` | `@rules_dart//dart:repositories.bzl`, `@rules_dart//dart:toolchain.bzl` | for unlisted Dart versions whose module compiler is not pinned |
| `reload_compiler`: the flag, and the field of `DartSdkInfo` and attribute of `dart_toolchain` of that name | `@rules_dart//dart:reload_compiler`, `@rules_dart//dart:toolchain.bzl` | whole hot reload sessions on every platform are proven with it (#2032); until then an edit that it judges wrongly would leave old code running: use the SDK's own compiler when in doubt (#2038) |
| `gradle_fallback` of `flutter_android_pin` | `@rules_flutter//flutter:android.bzl` | not planned: non-hermetic Gradle fallback for plugin projects the model cannot express |
| `flutter_dev` on iOS and macOS | `@rules_flutter//tools/flutter_dev` | its tests run in CI (planned for 1.2.0) |
| `flutter_dev` with Windows and Linux targets | `@rules_flutter//tools/flutter_dev` | the desktop platforms are stable |
| `flutter_ios_device_debug_app`: its name and its output | `@rules_flutter//flutter:ios.bzl` | a signed app of it has run on a real iPhone, with hot reload |
| Add-to-app: `flutter_ios_xcframeworks`, `flutter_android_aar` | `ios.bzl`, `android.bzl` | planned for 1.6.0 |
| `FlutterBundleInfo` and the `flutter_bundle_info` rule (new in 1.2.0) | `@rules_flutter//flutter:providers.bzl`; `defs.bzl`, `ios.bzl`, `macos.bzl` | #551's distribution target reads it |
| `embed_test_sources` | `@rules_flutter//flutter:embed_test_sources` | tests quote the conditions of asserts without loading the source of all they link |
| `analyzer_summaries`, `analyzer_split_summaries` | `@rules_dart//dart:analyzer_summaries`, `@rules_dart//dart:analyzer_split_summaries` | analysis summary optimizations settle (upcoming issues may change or remove them) |
| What only the suite host reads (`test_suite_host`, itself stable since rules_dart 1.10.0): `suite_host` of `DartTestRunnerInfo` and `dart_test_package`, `kind` of `dart_test_kernel`, `append_base` of `kernel_link_action` | `providers.bzl`, `utils.bzl` | not planned: how the rules build the host may change |
| `compiler` of `dart_web_test`, and `web_test_compiler` | `@rules_dart//dart:defs.bzl`, `@rules_dart//dart:web_test_compiler` | browser tests on web modules have run in real projects |
| `analyzer_summary_tool` | `@rules_dart//dart:analyzer_summary_tool` | worker CLI and protocol settle (custom lints remain unsupported) |
| `flutter_test_group` | `@rules_flutter//flutter:defs.bzl` | #1703 settles its API after field use; Linux and macOS only (Windows refused) |
| Worker mnemonics and `--worker_extra_flag` tuning options | `rules_dart/README.md`, `dart/consumer_big_module.bazelrc`, `dart/consumer_low_ram.bazelrc` | not planned: worker pools and flags change as optimization work lands |

Beta in 1.0.0:

| Item | Missing to become stable |
|---|---|
| Windows apps, also without plugins | the version resource of `Runner.rc` (#452), a generated plugin registrant (#454), the plugins' bundled libraries (#461) |
| Linux apps, also without plugins | a generated plugin registrant (#454), the plugins' bundled libraries (#461) |
| macOS apps whose plugins need large native packages (SwiftPM or CocoaPods) | a SwiftPM model for macOS (#485, planned for 1.1.0) and the CocoaPods model above |

macOS apps with plain plugins are stable. A build of a Windows or Linux app prints a beta notice with a link to the
list of known limits (#445).

## Messages

A rule or macro calls `print()` only for:

- a deprecation (above): once per target or extension use; it goes away when you move to the new name;
- the beta notice of a Windows or Linux app: `--@rules_flutter//flutter:desktop_beta_notice=false` turns it off
  (#445).

Anything else a rule wants to say is an error or a check (below). Bazel's `--ui_event_filters=-debug` hides every
`print()`, these included.

## Wrong results

When a build is green but the app it makes is wrong (a plugin is not registered, a library is not bundled), a minor
release may add a check for it. The check starts as a warning, or as a check that a feature or flag turns off (for
example `--features=-flutter_registrant_check`, #445), and becomes an error in a later minor release, named in that
release's notes.

A program that reaches one library in two builds whose code differs holds one of the two (#1884). The link of the
program names them in a warning. It becomes an error in a later minor release, once a release with the warning is out
and nobody has reported a false one.

One check is an error from its first release on (#1653): a file that lists a library which the target cannot compile as
its part. `dart` refuses such a file on every platform, and the names of the files decided whether the build failed
already. In a package of another repository, such as one from pub, the file is left out, and only a program that imports
it fails.

## Source discovery

A macro that finds files by itself (the `srcs` of a project's targets, a test's data, assets, plugin sources) may find
more in a minor release, to follow what stock `flutter` and `dart` do. A target that names its `srcs` itself never
changes.

## What stays for all of 1.x

- `env` of the test rules (`dart_test`, `flutter_test`) means what it means in 1.0.0; a later attribute turns on more
  (#612).
- The Dart Gazelle plugin stays at `@rules_dart//gazelle/dart`.
- The labels of the module extensions above and of their tags.

## Changes pending in open pull requests

[public_api_notes.json](public_api_notes.json) marks any entries of public-api.md that a pull request is removing (none currently pending).

Targets that a macro makes beside the one you name (`<name>_symbols`, `<name>_mapping`, `<name>_crashlytics_id` of
`flutter_android_app`) are listed in [What is public](#what-is-public) by hand for now. A follow-up gives each public
macro a `Targets:` section in its docstring, which the test can then read.

## How a change to the API is made

1. Change the code and its doc text ("Experimental." or "Deprecated." first, where it applies).
2. Run `python3 -I docs/public_api_test.py --update` from the repository root and commit `docs/public-api.md`; it also
   drops the notes in `public_api_notes.json` that the change completes. It also writes `rules_dart/docs/api.txt` and
   `rules_flutter/docs/api.txt` (it runs `bazel run //docs:api_test -- --write=PATH` in each module), the API as one
   line per attribute, parameter, field, tag, flag and output group, with types and defaults; commit them too.
   `//docs:api_test` of each module fails while its file is behind the code. Output groups are the one part written
   by hand there (`output_group <rule or macro> <group>`).
3. A removal or rename of a stable name follows [Deprecation](#deprecation); a breaking change also needs the `!`
   commit and the upgrade steps. The `PR commit messages` check compares each `api.txt` with the module's last
   release tag (`docs/api_release_check.py`): a line that is gone or changed (a new default too) needs a commit with
   `!` in its title that removes it, unless the line was experimental or beta or is a listed
   [default that changes no result](#defaults-that-change-no-result), whose entry is merged before the change. Added
   lines need nothing; a stable line that becomes experimental or beta needs the `!` too, since the next release may
   drop it. The last release is the module's highest version tag reachable from the pull request's base.
