# API stability: what 1.x promises

What `ai_rules_dart` (`@rules_dart`) and `ai_rules_flutter` (`@rules_flutter`) promise about their API from 1.0.0 on:
which files, names, attributes and flags are public, how a name goes away, and which parts may still change. Read it
before you depend on a name or plan an upgrade. Versions of Flutter, Dart, Bazel and Xcode are a separate page
(`docs/SUPPORT.md`, issue #433).

## What is public

The public API is every name in [public-api.md](public-api.md). That list is made from the code by
[`public_api_test.py`](public_api_test.py), and a pull request that adds, removes or renames a public name fails
that test until the list says the same. The rule it applies:

- **Files**: a `.bzl` file you can `load()` (its load visibility is public) that is not in a folder named `private`,
  `internal`, `tests` or `e2e`, nor in a module's `docs`, `tools` (but for `tools/apple_pin`, `tools/flutter_dev` and
  `tools/swiftpm_pin` of `rules_flutter`, which users run) or other development folders.
- **Names**: what such a file exports (rules, macros, providers, module extensions and their tags, functions,
  constants), with their attributes, parameters and fields. Names that start with `_` are never public.
- **Targets**: every target with `//visibility:public` in a public package: flags and settings, toolchain types,
  runnable targets (`bazel run @rules_dart//dart`, `bazel run @rules_flutter//flutter:pub`,
  `bazel run @rules_flutter//tools/flutter_dev`, `bazel run @rules_dart//dart/pub/plan`), `bzl_library` targets and
  exported files.
- **Build features**: the features a rule reads, which you turn on or off with `--features` or
  `package(features = ...)`, such as `dart_layering_check` and `analyze_size`.
- **Gazelle**: the directives of the Dart Gazelle plugin, and the plugin's label `@rules_dart//gazelle/dart`, which
  stays in `rules_dart` for all of 1.x (`rules_dart/docs/adr/0007-gazelle-plugin-in-the-core-module.md`).
- **Made when a repository is fetched**, so not in the list but public all the same: the macros of a pin's repository
  (`flutter_android_app`, `flutter_android_apk_test` and `flutter_android_bundle_test` in `@android_model//:defs.bzl`),
  the targets the pub hubs make for each package, and the targets a documented macro makes beside the one you name
  (`<name>_debug_info` and `<name>_obfuscation_map` of a profile or release `flutter_android_app`).
- **Output groups** named in a module's README:

  | Module | Output group | On |
  |---|---|---|
  | `rules_dart` | `snapshot`, `debug_info` | `dart_binary` |
  | `rules_dart` | `dart_analyze`, `dart_format` | every target the `dart_analyze` aspect visits |
  | `rules_dart` | `dart_fix_manifest`, `dart_fix_fixes` | `dart_fix` targets only, not the aspect on other targets (#822) |
  | `rules_flutter` | `obfuscation_map` | `flutter_application` |
  | `rules_flutter` | `flutter_assets` | `flutter_ios_framework` with `split_debug_assets` |
  | `rules_flutter` | `hdrs`, `srcs` | `flutter_ios_registrant_gen` |
  | `rules_flutter` | `engine_maven` | `flutter_android_aar` |
  | `rules_flutter` | `test_kernel`, `test_assets` | `flutter_test` |

- **Pin files**: `android_model.json`, `apple_model.json` and `swiftpm_model.json` (see below).

The files per module, today (public-api.md has every name in them):

| Module | Files to load | Module extensions |
|---|---|---|
| `rules_dart` | `@rules_dart//dart:analyze.bzl`, `@rules_dart//dart:defs.bzl`, `@rules_dart//dart:extensions.bzl`, `@rules_dart//dart:import_check.bzl`, `@rules_dart//dart:prebuilt_tools.bzl`, `@rules_dart//dart:project.bzl`, `@rules_dart//dart:providers.bzl`, `@rules_dart//dart:repositories.bzl`, `@rules_dart//dart:toolchain.bzl`, `@rules_dart//dart:utils.bzl`, `@rules_dart//dart/pub:defs.bzl`, `@rules_dart//dart/pub:extensions.bzl`, `@rules_dart//dart/pub:pinned_sources.bzl`, `@rules_dart//dart/pub:project.bzl`, `@rules_dart//dart/pub:pub_lock_hub.bzl`, `@rules_dart//dart/pub:pub_lock_package.bzl`, `@rules_dart//dart/pub:pub_lock_scc.bzl`, `@rules_dart//dart/pub:pub_plan.bzl`, `@rules_dart//dart/pub:pub_scan.bzl`, `@rules_dart//dart/pub:pub_scanner.bzl`, `@rules_dart//dart/pub:pub_scc.bzl`, `@rules_dart//dart/pub:yaml.bzl`, `@rules_dart//dart/pub/plan:defs.bzl` | `dart`, `pub` |
| `rules_flutter` | `@rules_flutter//flutter:android.bzl`, `@rules_flutter//flutter:defs.bzl`, `@rules_flutter//flutter:dev_files.bzl`, `@rules_flutter//flutter:extensions.bzl`, `@rules_flutter//flutter:ios.bzl`, `@rules_flutter//flutter:linux.bzl`, `@rules_flutter//flutter:macos.bzl`, `@rules_flutter//flutter:native_assets.bzl`, `@rules_flutter//flutter:providers.bzl`, `@rules_flutter//flutter:repositories.bzl`, `@rules_flutter//flutter:toolchain.bzl`, `@rules_flutter//flutter:utils.bzl`, `@rules_flutter//flutter:web.bzl`, `@rules_flutter//flutter:windows.bzl` | `flutter`, `android_model`, `apple_model` |

The test checks that this table names exactly the public files and module extensions. Before 1.0.0, issue #434 moves the helpers of
`rules_dart` that only the rules themselves use (most of `dart/pub/*.bzl`) to `internal`, and #435 hides the internal
attributes and flags of `rules_flutter`; the list shrinks with them.

### Not promised

- Anything in a `private` or `internal` folder, and every name, attribute or field that starts with `_`.
- Action mnemonics and progress messages, the names and layout of files that are in no output group and no provider
  field, and the bytes of any output (a new Flutter or Dart release changes them anyway).
- The text of messages and errors, beyond what [Messages](#messages) says.
- The e2e workspaces, the tests and the development tools of the modules.

## Versions: SemVer from 1.0.0

From 1.0.0, each module follows [Semantic Versioning](https://semver.org/):

- **Major** (2.0.0): may remove or change public API, after the deprecation below.
- **Minor** (1.x.0): new API, new deprecations, changes to experimental and beta parts, and new checks that start as
  warnings (see [Wrong results](#wrong-results)).
- **Patch** (1.x.y): fixes only. No public name, attribute, default or flag changes.

A breaking change needs a major release, with an entry in the upgrade steps (`docs/upgrading.md`, #442) and a `!`
commit. The two modules are versioned apart; each release of `rules_flutter` names the lowest `rules_dart` it needs.

## Pin files

`android_model.json`, `apple_model.json` and `swiftpm_model.json` are public. A pin file written by 1.0.0 loads in
every 1.x release: new data goes into new optional keys that an older file does not have, and the schema number of a
pin file goes up only in a major release. A newer release that needs data an old pin file lacks fails with the command
that writes the pin again, never with a wrong build. The names and shapes of the extension tags that read them are
settled by #437 before 1.0.0.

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
| `rules_flutter` | `flutter.pub(swift_package_resolved, swift_package_sha256, swift_package_build_files)` | `swiftpm_model` (iOS now, macOS with #485); docs only, no message (#756, #758) |
| `rules_flutter` | `flutter_native_library(binding_contract)` and `FlutterNativeLibraryInfo.binding_contract` | none: nothing reads it since #918 (#921) |

## Native packages of Apple plugins

As decided in #756 (owner decision of 2026-12-15):

| Way | In 1.x |
|---|---|
| `apple_model.pin` (CocoaPods, `flutter_apple_pin`, `apple_model.json`) | stable on iOS, fully supported for all of 1.x, new features included |
| `swiftpm_model` (`bazel run //:swiftpm_pin`, `swiftpm_model.json`) | stable on iOS and supported |
| `swift_package_resolved`, `swift_package_sha256`, `swift_package_build_files` | deprecated in the docs, no message; removed in 2.0.0 (#758) |
| `ios_podfile_lock`, `ios_pod_deps`, `ios_pod_ignore` | removed in 1.0.0 (#920) |
| `swift_package_product_deps`, `ios_plugin_deps`, `ios_plugin_defines` | stable |

Neither model is recommended over the other: an app picks by whether SwiftPM is on in its pubspec, and an app with
both uses both. The CocoaPods model on macOS is experimental (below).

## Experimental and beta

- **Experimental**: the doc text starts with "Experimental." (a flag: its comment). It may change or go away in a
  minor release, with a release note and no deprecation period. Never in a patch release.
- **Beta**: a whole platform or kind of app. Its API follows the same rule as experimental, and its builds may print
  a notice. Each item says what is missing to become stable.

Experimental in 1.0.0 (public-api.md marks those that are Starlark names):

| Item | Where | Stable when |
|---|---|---|
| `closed_outlines` | `@rules_dart//dart:closed_outlines` | not planned: its outputs grow a lot on deep graphs |
| `dart_link_hook` and `link_hook_assets` | `@rules_dart//dart:defs.bzl`, `flutter_application` | recorded uses and link hooks are stable in the Dart SDK |
| `owned` and `edges` of `DartKernelInfo` | `@rules_dart//dart:providers.bzl` | #765 settles their shape |
| `gradle_fallback` of `flutter_android_pin` | `@rules_flutter//flutter:android.bzl` | its doc text says so once #956 merges (both edit that text) |
| `flutter_dev` on iOS and macOS | `@rules_flutter//tools/flutter_dev` | its tests run in CI (planned for 1.2.0) |
| `flutter_dev` with Windows and Linux targets | `@rules_flutter//tools/flutter_dev` | the desktop platforms are stable |
| Add-to-app: `flutter_ios_xcframeworks`, `flutter_android_aar` | `ios.bzl`, `android.bzl` | planned for 1.6.0 |
| The CocoaPods model (`apple_model.pin`) for macOS plugins | `@rules_flutter//flutter:ios.bzl` | CI builds a macOS app with pods from the model |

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

## Source discovery

A macro that finds files by itself (the `srcs` of a project's targets, a test's data, assets, plugin sources) may find
more in a minor release, to follow what stock `flutter` and `dart` do. A target that names its `srcs` itself never
changes.

## What stays for all of 1.x

- `env` of the test rules (`dart_test`, `flutter_test`) means what it means in 1.0.0; a later attribute turns on more
  (#612).
- The Dart Gazelle plugin stays at `@rules_dart//gazelle/dart`.
- The labels of the module extensions above and of their tags, but for the changes #437 makes before 1.0.0.

## Changes pending in open pull requests

[public_api_notes.json](public_api_notes.json) marks the entries of public-api.md that an open pull request removes,
deprecates or adds (#961, #956, #957, #965, #964, #920, #918, #930, #946, #948, and issue #921). One change is not in
that list, because the test cannot read it:

- #958 adds the target `<app>_crashlytics_id` of `flutter_android_app` (an Android release with the Crashlytics Gradle
  plugin).

Targets that a macro makes beside the one you name (this one, `<name>_debug_info`, `<name>_obfuscation_map`) are
listed here by hand for now. A follow-up gives each public macro a `Targets:` section in its docstring, which the test
can then read.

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
   `!` in its title that removes it, unless the line was experimental or beta. Added lines need nothing; a stable
   line that becomes experimental or beta needs the `!` too, since the next release may drop it. The last release
   is the module's highest version tag reachable from the pull request's base.
